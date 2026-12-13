library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;
use work.PKG_USB.all;

entity USB_TX is
generic 
(
    TX_MSG_BYTES                    : integer := 16  -- This is the maximum number of bytes in our shift register.
);
port
(
    rst                             : in std_logic;
    clk_48MHz                       : in std_logic;
    
    tx_new_message_rdy              : in std_logic; -- control signal that indicates a new message is ready to be transmitted.
    tx_bits                         : in integer;   -- is the number of tx bits to transmitted, includes the message bits + 8 bits in the PID field
    tx_message                      : in std_logic_vector(TX_MSG_BYTES*8 - 1 downto 0);
    crc_bits                        : in integer; -- this is the number of CRC bits to add to the message. either 0 or 16.
    tx_complete                     : out std_logic; -- This is asserted (goes high) when the USB transmitter has completed an operation.
    
    usb_dp                          : out std_logic;  -- USB D+ line
    usb_dm                          : out std_logic   -- USB D- line

);
end entity;


architecture rtl of USB_TX is
    
    type SMState_type is
    (
       SM_IDLE,
       SM_WAIT_FOR_TIME_PULSE_1, -- This state will check for TP1
       SM_NEXT_BIT,
       SM_DATA_PREP,
       SM_TX_BIT,
       SM_CRC_PREP,
       SM_STUFF_BIT_PREP,
       SM_SE0_1,
       SM_SE0_2,
       SM_BUS_IDLE_STATE,
       SM_TRI_STATE
    );
    
    
    type USB_BIT_Type is
    (
        USB_BIT_TRISTATE,
        USB_BIT_SE0,
        USB_BIT_ONE,
        USB_BIT_ZERO,
        USB_BIT_BUS_IDLE
    );
    
    signal TimePulse                    : std_logic_vector(4 downto 1);
    signal ConsecutiveOnesCount         : unsigned(2 downto 0);
    signal StuffBitRequired             : std_logic;
    signal TheNewBit                    : USB_BIT_Type;
    signal data_shift_enable            : std_logic;
    signal tx_data_bit                  : std_logic;
    signal tx_data_for_crc_calc         : std_logic;
    signal all_data_bits_transmitted    : std_logic;
    
    
    signal crc_result_rdy               : std_logic;
    signal crc_result                   : std_logic_vector(15 downto 0);

    signal crc_shift_enable             : std_logic;
    signal crc_bit                      : std_logic;
    signal all_crc_bits_transmitted     : std_logic;
   
    signal SMState                      : SMState_type;
    
    signal dp_q                         : std_logic;  -- D+ value we drive when enabled
    signal dm_q                         : std_logic;  -- D- value we drive when enabled
    signal usb_oe                       : std_logic;  -- '1' = we are driving the bus
    
begin

    usb_dp <= dp_q when usb_oe = '1' else 'Z';
    usb_dm <= dm_q when usb_oe = '1' else 'Z';
    
    CRC_GEN: entity USBCRC16
    port map
    (
        rst                 => rst,
        clk_48MHz           => clk_48MHz,
        
        init_crc            => tx_new_message_rdy,
        msg_bit             => tx_data_for_crc_calc, -- This is the current bit of the message that needs to be shifted in to our LFSR
        msg_bit_rdy         => data_shift_enable,
        
        number_of_bits      => tx_bits - 8,
        
        crc16_out           => crc_result,
        crc16_rdy           => crc_result_rdy
    );

    DATA_SR : entity ShiftRegister
    generic map
    (
        ROTATE_TO_RIGHT     => true,
        PEEK_INDEX          => 16,
        N                   => TX_MSG_BYTES*8 + 8
    )
    port map
    (
        rst                 => rst,
        clk                 => clk_48MHz,
                          
        load_sr             => tx_new_message_rdy,
        load_value          => tx_message & USB_SYNC_FIELD,

        bits_to_shift       => tx_bits + 8,
        shift_sr            => data_shift_enable,
                            
        serial_out          => tx_data_bit,
        peek_value          => tx_data_for_crc_calc,
                           
        all_bits_shifted    => all_data_bits_transmitted
    );
    
    
    CRC_SR: entity ShiftRegister
    generic map
    (
        ROTATE_TO_RIGHT     => false,
        PEEK_INDEX          => 0,
        N                   => 16
    )
    port map
    (
        rst                 => rst,
        clk                 => clk_48MHz,
        
        load_sr             => crc_result_rdy,
        load_value          => crc_result,
        
        bits_to_shift       => crc_bits,
        shift_sr            => crc_shift_enable,
        
        serial_out          => crc_bit,
        peek_value          => open,
        
        all_bits_shifted    => all_crc_bits_transmitted
    );


    TimePulseGenerator:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            TimePulse <= "0100";
        elsif rising_edge(clk_48MHz) then    
            TimePulse <= TimePulse(3 downto 1) & TimePulse(4);
        end if;
    end process;
    
    
    DriveUSBBus:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            -- Off the bus, with the line state parked at J (D+ high, D- low: full-speed idle).
            usb_oe <= '0';
            dp_q   <= '1';
            dm_q   <= '0';
        elsif rising_edge(clk_48MHz) then    
            
            if TimePulse(4) = '1' then
                
                case TheNewBit is
                    when USB_BIT_TRISTATE   =>
                        -- Release the bus. Park at J so the next packet's first bit (a sync ZERO)
                        -- toggles J -> K without reading the pins.
                        usb_oe <= '0';
                        dp_q   <= '1';
                        dm_q   <= '0';
                    when USB_BIT_SE0        => usb_oe <= '1'; dp_q <= '0';       dm_q <= '0';
                    when USB_BIT_ONE        => usb_oe <= '1';                    -- NRZI: no transition
                    when USB_BIT_ZERO       => usb_oe <= '1'; dp_q <= not(dp_q); dm_q <= not(dm_q); -- NRZI: transition
                    when USB_BIT_BUS_IDLE   => usb_oe <= '1'; dp_q <= '1';       dm_q <= '0';    -- drive J after the EOP
                    when others             => usb_oe <= '0';
                end case;

            end if;

        end if;
    end process;
   

    DetectStringOfOnes:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            ConsecutiveOnesCount <= (others => '0');
            StuffBitRequired <= '0';
        elsif rising_edge(clk_48MHz) then    
            
            if TimePulse(4) = '1' then
            
                if TheNewBit = USB_BIT_ONE then
                    ConsecutiveOnesCount <= ConsecutiveOnesCount + 1;
                else
                    ConsecutiveOnesCount <= (others => '0');
                end if;
                
            end if;
            
            if ConsecutiveOnesCount = "110" then
                StuffBitRequired <= '1';
            else
                StuffBitRequired <= '0';
            end if;
            
        end if;
    end process;
    
    
    TxStateMachine:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            SMState <= SM_IDLE;
            data_shift_enable <= '0';
            crc_shift_enable <= '0';
            tx_complete <= '0';
            TheNewBit <= USB_BIT_TRISTATE;
        elsif rising_edge(clk_48MHz) then 
        
            case SMState is
            
                when SM_IDLE =>
                    data_shift_enable <= '0';
                    crc_shift_enable <= '0';
                    TheNewBit <= USB_BIT_TRISTATE;
                    tx_complete <= '0';
                    
                    if tx_new_message_rdy = '1' then
                        SMState <= SM_WAIT_FOR_TIME_PULSE_1;
                    end if;
                    
                when SM_WAIT_FOR_TIME_PULSE_1 => -- This state is synchronous with TimePulse(1)
                    if TimePulse(1) = '1' then
                        SMState <= SM_NEXT_BIT;
                    end if;
                    
                when SM_NEXT_BIT => -- This state is synchronous with TimePulse(2)
                    if StuffBitRequired = '1' then
                        SMState <= SM_STUFF_BIT_PREP;
                    elsif all_data_bits_transmitted = '0' then
                        SMState <= SM_DATA_PREP;
                    elsif all_crc_bits_transmitted = '0' then
                        SMState <= SM_CRC_PREP;
                    else
                        SMState <= SM_SE0_1;
                    end if;
                    
                when SM_DATA_PREP =>  -- This state is synchronous with TimePulse(3)
                    SMState <= SM_TX_BIT;
                    data_shift_enable <= '1';
                    
                    case tx_data_bit is
                        when '0'    => TheNewBit <= USB_BIT_ZERO;
                        when others => TheNewBit <= USB_BIT_ONE;
                    end case;
                    
                when SM_TX_BIT =>  -- This state is synchronous with TimePulse(4)
                    SMState <= SM_WAIT_FOR_TIME_PULSE_1;
                    data_shift_enable <= '0';
                    crc_shift_enable <= '0';
                    
                when SM_CRC_PREP =>  -- This state is synchronous with TimePulse(3)
                    SMState <= SM_TX_BIT;
                    crc_shift_enable <= '1';
                    
                    case crc_bit is
                        when '0'    => TheNewBit <= USB_BIT_ZERO;
                        when others => TheNewBit <= USB_BIT_ONE;
                    end case;
                    
                when SM_STUFF_BIT_PREP =>
                    SMState <= SM_TX_BIT;
                    TheNewBit <= USB_BIT_ZERO;
                
                when SM_SE0_1 =>
                    if TimePulse(3) = '1' then
                        SMState <= SM_SE0_2;
                        TheNewBit <= USB_BIT_SE0;
                    end if;
                    
                when SM_SE0_2 =>
                    if TimePulse(3) = '1' then
                        SMState <= SM_BUS_IDLE_STATE;
                        TheNewBit <= USB_BIT_SE0;
                    end if;
                    
                when SM_BUS_IDLE_STATE =>
                    if TimePulse(3) = '1' then
                        SMState <= SM_TRI_STATE;
                        TheNewBit <= USB_BIT_BUS_IDLE;
                    end if;
                    
                when SM_TRI_STATE =>
                    if TimePulse(3) = '1' then
                        SMState <= SM_IDLE;
                        TheNewBit <= USB_BIT_TRISTATE;
                        tx_complete <= '1';
                    end if;
                
                when others => SMState <= SM_IDLE;
                
            end case;
            
        end if;
    end process;

end rtl;