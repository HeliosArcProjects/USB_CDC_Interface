library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;
use work.PKG_USB.all;

entity USB_RX is
generic 
(
    USB_BUFFER_BYTES        : integer
);
port
(
    rst                     : in std_logic;
    clk_48MHz               : in std_logic;
    usb_reset               : out std_logic;
    
    rx_new_message_rdy      : out std_logic; -- Flag to indicate a new rx message is available from rx_message
    rx_message              : out std_logic_vector(USB_BUFFER_BYTES*8-1 downto 0); -- This is the message itself.
    rx_bytes_in_message     : out unsigned(6 downto 0); -- This is the number of bytes in the message
    rx_receving_packet      : out std_logic; -- indicates that the receiver is currently in the middle of receiving a message from the host
    
    usb_dp                  : in std_logic;
    usb_dm                  : in std_logic
);
end entity;


architecture rtl of USB_RX is

    signal usb_dp_synced        : std_logic;
    signal usb_dm_synced        : std_logic;
    signal usb_rst_counter      : unsigned(6 downto 0); -- 7-bit number will allow us to count up to 127
    
    signal se0_state            : std_logic;
    signal diff_state           : std_logic;
    signal data_bit             : std_logic;
    signal sample_clk           : std_logic;
    signal rx_complete          : std_logic;
    
    signal bits_received        : unsigned(9 downto 0);
    
    signal ShiftReg             : std_logic_vector(USB_BUFFER_BYTES*8-1 downto 0);
    signal EnableReg            : std_logic_vector(USB_BUFFER_BYTES*8-1 downto 0);
    
begin

    SyncDP : entity Sync
    generic map
    (
        CHAIN_LENGTH    => 2,
        DEFAULT_STATE   => '1'
    )
    port map
    (
        rst     => '0',
        clk     => clk_48MHz,
        
        din     => usb_dp,
        dout    => usb_dp_synced
    );
    
    SyncDM : entity Sync
    generic map
    (
        CHAIN_LENGTH    => 2,
        DEFAULT_STATE   => '0'
    )
    port map
    (
        rst     => '0',
        clk     => clk_48MHz,
        
        din     => usb_dm,
        dout    => usb_dm_synced
    );

    DIFF_STATE_Process:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            diff_state <= '1';
        elsif rising_edge(clk_48MHz) then
            diff_state <= usb_dp_synced and not(usb_dm_synced);
        end if;
    end process;
    
    SE0_STATE_Process:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            se0_state <= '0';
        elsif rising_edge(clk_48MHz) then
            se0_state <= not(usb_dp_synced) and not(usb_dm_synced);
        end if;
    end process;
    
    USB_Reset_Detect:process(clk_48MHz)
    begin
        if rising_edge(clk_48MHz) then
            if se0_state = '1' then
                if usb_rst_counter > USB_RESET_TIME then
                    usb_reset <= '1';
                else
                    usb_reset <= '0';
                    usb_rst_counter <= usb_rst_counter + 1;
                end if;
            else
                usb_rst_counter <= (others => '0');
                usb_reset <= '0';
            end if;
        end if;
    end process;
    
    
    BIT_SAMPLER : entity USB_RX_BIT_SAMPLER
    port map
    (
        rst             => rst,
        clk_48MHz       => clk_48MHz,
        
        usb_se0         => se0_state,
        usb_diff        => diff_state,
        
        data_bit        => data_bit,
        sample_clk      => sample_clk,
        rx_complete     => rx_complete
    );

    Rx_Packet_Generator:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            rx_receving_packet <= '0';
            rx_new_message_rdy <= '0';
            rx_bytes_in_message <= (others => '0');
            rx_message <= (others => '0');
            bits_received <= (others => '0');
            ShiftReg <= (others => '0');
            EnableReg(EnableReg'left downto 1) <= (others => '0');
            EnableReg(0) <= '1';
        elsif rising_edge(clk_48MHz) then
            
            if sample_clk = '1' then
                for i in 0 to EnableReg'left loop
                    if EnableReg(i) = '1' then
                        ShiftReg(i) <= data_bit;
                    end if;
                end loop;
            end if;
            
            if rx_complete = '1' then
                EnableReg(EnableReg'left downto 1) <= (others => '0');
                EnableReg(0) <= '1';
                bits_received <= (others => '0');
            elsif sample_clk = '1' then
                EnableReg <= EnableReg(EnableReg'left-1 downto 0)  & '0';
                bits_received <= bits_received + 1;
            end if;
                
            if rx_complete = '1' and ShiftReg(7 downto 0) = USB_SYNC_FIELD then
                rx_bytes_in_message <= bits_received(bits_received'left downto 3);
                rx_message <= ShiftReg;
            end if;
            
            rx_new_message_rdy <= rx_complete;
            
            if sample_clk = '1' then
                rx_receving_packet <= '1';
            elsif rx_complete = '1' then
                rx_receving_packet <= '0';
            end if;
            
        end if;
    end process;

end rtl;