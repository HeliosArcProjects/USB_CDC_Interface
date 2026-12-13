--------------------------------------------------------------------------------
-- USB_TX
--
-- The USB transmitter. It sends one packet on D+/D-:
--
--   SYNC | PID | data (tx_bits - 8 bits) | CRC16 (crc_bits bits) | EOP
--
-- and then releases the bus (tri-state) so the host can drive it.
--
-- How to use it
-- -------------
-- Put the PID in tx_message(7 downto 0) and any data above it, LSB first.
-- Set tx_bits  = 8 + number of data bits (8 for a handshake or a ZLP).
-- Set crc_bits = 16 for a data packet, 0 for a handshake (ACK/NAK/STALL).
-- Pulse tx_new_message_rdy for one clock. tx_complete pulses for one clock
-- once the packet has gone and the bus has been released.
-- The SYNC field and the CRC are added here.
--
-- How it works
-- ------------
-- At 48 MHz each 12 Mbit/s bit lasts 4 clocks. TimePulse is a ring of four
-- one-hot bits that splits each bit time into four phases:
--
--   TimePulse(1) : SM_WAIT_FOR_TIME_PULSE_1 sees phase 1
--   TimePulse(2) : SM_NEXT_BIT decides what the next bit is
--   TimePulse(3) : SM_DATA_PREP / SM_CRC_PREP / SM_STUFF_BIT_PREP set TheNewBit
--   TimePulse(4) : DriveUSBBus puts TheNewBit on the bus (SM_TX_BIT)
--
-- Two shift registers feed the bits:
--   DATA_SR : SYNC & PID & data, sent LSB first (tx_bits + 8 bits).
--   CRC_SR  : the CRC16, sent MSB first (crc_bits bits).
--
-- The CRC is worked out on the fly. USBCRC16 reads DATA_SR at bit 16, which
-- is 16 bits ahead of the bit being sent. While SYNC and PID go out it is
-- already reading the data, so the CRC is ready (and loaded into CRC_SR)
-- before the last data bit has been sent.
--
-- Line coding
-- -----------
--  * NRZI: a '0' toggles the line, a '1' leaves it as it is.
--  * Bit stuffing: after six '1's in a row a '0' is inserted.
--  * EOP: two bit-times of SE0 then one bit-time of J, then tri-state.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.PKG_USB.all;

entity USB_TX is
generic
(
    TX_MSG_BYTES                    : integer := 16  -- Size of tx_message in bytes (PID + largest data field)
);
port
(
    rst                             : in std_logic;
    clk_48MHz                       : in std_logic;

    tx_new_message_rdy              : in std_logic; -- One-clock pulse: send the packet in tx_message
    tx_bits                         : in integer;   -- Bits to send from tx_message: 8 (PID) + data bits
    tx_message                      : in std_logic_vector(TX_MSG_BYTES*8 - 1 downto 0);  -- PID in bits 7..0, data above it
    crc_bits                        : in integer;   -- CRC bits to append: 16 for a data packet, 0 for a handshake
    tx_complete                     : out std_logic; -- One-clock pulse: packet sent and bus released

    usb_dp                          : out std_logic;  -- USB D+ line
    usb_dm                          : out std_logic   -- USB D- line
);
end entity;


architecture rtl of USB_TX is

    type SMState_type is
    (
       SM_IDLE,
       SM_WAIT_FOR_TIME_PULSE_1,    -- Wait for phase 1 of a bit time
       SM_NEXT_BIT,                 -- Phase 2: stuff bit, data bit, CRC bit or EOP?
       SM_DATA_PREP,                -- Phase 3: next bit comes from DATA_SR
       SM_TX_BIT,                   -- Phase 4: the bit goes onto the bus
       SM_CRC_PREP,                 -- Phase 3: next bit comes from CRC_SR
       SM_STUFF_BIT_PREP,           -- Phase 3: next bit is a stuffed '0'
       SM_SE0_1,                    -- EOP: first bit-time of SE0
       SM_SE0_2,                    -- EOP: second bit-time of SE0
       SM_BUS_IDLE_STATE,           -- EOP: one bit-time of J
       SM_TRI_STATE                 -- Release the bus
    );


    -- What to drive on the bus at the next TimePulse(4)
    type USB_BIT_Type is
    (
        USB_BIT_TRISTATE,       -- Release the bus
        USB_BIT_SE0,            -- Both lines low
        USB_BIT_ONE,            -- NRZI '1': keep the line as it is
        USB_BIT_ZERO,           -- NRZI '0': toggle the line
        USB_BIT_BUS_IDLE        -- Drive J
    );

    signal TimePulse                    : std_logic_vector(4 downto 1);  -- One-hot bit-time phase
    signal ConsecutiveOnesCount         : unsigned(2 downto 0);         -- '1's sent in a row
    signal StuffBitRequired             : std_logic;                    -- Six '1's sent: the next bit must be a stuffed '0'
    signal TheNewBit                    : USB_BIT_Type;
    signal data_shift_enable            : std_logic;                    -- Move DATA_SR on to the next bit
    signal tx_data_bit                  : std_logic;                    -- Current bit of DATA_SR
    signal tx_data_for_crc_calc         : std_logic;                    -- DATA_SR bit 16 places ahead, for the CRC
    signal all_data_bits_transmitted    : std_logic;


    signal crc_result_rdy               : std_logic;
    signal crc_result                   : std_logic_vector(15 downto 0);

    signal crc_shift_enable             : std_logic;                    -- Move CRC_SR on to the next bit
    signal crc_bit                      : std_logic;                    -- Current bit of CRC_SR
    signal all_crc_bits_transmitted     : std_logic;

    signal SMState                      : SMState_type;

    signal dp_q                         : std_logic;  -- D+ value we drive when enabled
    signal dm_q                         : std_logic;  -- D- value we drive when enabled
    signal usb_oe                       : std_logic;  -- '1' = we are driving the bus

begin

    -- Tri-state outputs. We only drive the bus while sending a packet.
    usb_dp <= dp_q when usb_oe = '1' else 'Z';
    usb_dm <= dm_q when usb_oe = '1' else 'Z';

    -- CRC of the data field, fed 16 bits ahead of the bus (see the header).
    CRC_GEN: entity work.USBCRC16
    port map
    (
        rst                 => rst,
        clk_48MHz           => clk_48MHz,

        init_crc            => tx_new_message_rdy,
        msg_bit             => tx_data_for_crc_calc,
        msg_bit_rdy         => data_shift_enable,

        number_of_bits      => tx_bits - 8,         -- Data bits only (PID not included)

        crc16_out           => crc_result,
        crc16_rdy           => crc_result_rdy
    );

    -- SYNC, PID and data, sent LSB first.
    DATA_SR : entity work.ShiftRegister
    generic map
    (
        ROTATE_TO_RIGHT     => true,
        PEEK_INDEX          => 16,                  -- 16 bits ahead: skips SYNC + PID
        N                   => TX_MSG_BYTES*8 + 8   -- tx_message + SYNC
    )
    port map
    (
        rst                 => rst,
        clk                 => clk_48MHz,

        load_sr             => tx_new_message_rdy,
        load_value          => tx_message & USB_SYNC_FIELD,  -- SYNC goes out first

        bits_to_shift       => tx_bits + 8,                  -- + 8 for SYNC
        shift_sr            => data_shift_enable,

        serial_out          => tx_data_bit,
        peek_value          => tx_data_for_crc_calc,

        all_bits_shifted    => all_data_bits_transmitted
    );

    -- CRC16, sent MSB first. Loaded as soon as the CRC is ready.
    CRC_SR: entity work.ShiftRegister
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

        bits_to_shift       => crc_bits,            -- 0 for a handshake: no CRC is sent
        shift_sr            => crc_shift_enable,

        serial_out          => crc_bit,
        peek_value          => open,

        all_bits_shifted    => all_crc_bits_transmitted
    );


    -- A '1' that walks round TimePulse: 1 -> 2 -> 3 -> 4 -> 1 ... (one bit time = 4 clocks)
    TimePulseGenerator:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            TimePulse <= "0100";
        elsif rising_edge(clk_48MHz) then
            TimePulse <= TimePulse(3 downto 1) & TimePulse(4);
        end if;
    end process;


    -- Drive the bus once per bit time, at TimePulse(4).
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
                        -- Release the bus. Park at J so the next packet's first bit (a SYNC '0')
                        -- toggles J -> K without reading the pins.
                        usb_oe <= '0';
                        dp_q   <= '1';
                        dm_q   <= '0';
                    when USB_BIT_SE0        => usb_oe <= '1'; dp_q <= '0';       dm_q <= '0';
                    when USB_BIT_ONE        => usb_oe <= '1';                    -- NRZI: no transition
                    when USB_BIT_ZERO       => usb_oe <= '1'; dp_q <= not(dp_q); dm_q <= not(dm_q); -- NRZI: transition
                    when USB_BIT_BUS_IDLE   => usb_oe <= '1'; dp_q <= '1';       dm_q <= '0';    -- Drive J after the SE0s
                    when others             => usb_oe <= '0';
                end case;

            end if;

        end if;
    end process;


    -- Count the '1's sent in a row. Six in a row means the next bit must be a
    -- stuffed '0'. Any other bit (including a stuffed '0') clears the count.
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

                when SM_WAIT_FOR_TIME_PULSE_1 =>
                    if TimePulse(1) = '1' then
                        SMState <= SM_NEXT_BIT;
                    end if;

                when SM_NEXT_BIT => -- Phase 2. Stuff bits come first, then data, then CRC, then the EOP.
                    if StuffBitRequired = '1' then
                        SMState <= SM_STUFF_BIT_PREP;
                    elsif all_data_bits_transmitted = '0' then
                        SMState <= SM_DATA_PREP;
                    elsif all_crc_bits_transmitted = '0' then
                        SMState <= SM_CRC_PREP;
                    else
                        SMState <= SM_SE0_1;
                    end if;

                when SM_DATA_PREP =>  -- Phase 3
                    SMState <= SM_TX_BIT;
                    data_shift_enable <= '1';   -- DATA_SR moves on at the end of phase 4

                    case tx_data_bit is
                        when '0'    => TheNewBit <= USB_BIT_ZERO;
                        when others => TheNewBit <= USB_BIT_ONE;
                    end case;

                when SM_TX_BIT =>  -- Phase 4: DriveUSBBus puts TheNewBit on the bus now
                    SMState <= SM_WAIT_FOR_TIME_PULSE_1;
                    data_shift_enable <= '0';
                    crc_shift_enable <= '0';

                when SM_CRC_PREP =>  -- Phase 3
                    SMState <= SM_TX_BIT;
                    crc_shift_enable <= '1';    -- CRC_SR moves on at the end of phase 4

                    case crc_bit is
                        when '0'    => TheNewBit <= USB_BIT_ZERO;
                        when others => TheNewBit <= USB_BIT_ONE;
                    end case;

                when SM_STUFF_BIT_PREP =>  -- Phase 3. Neither shift register moves.
                    SMState <= SM_TX_BIT;
                    TheNewBit <= USB_BIT_ZERO;

                -- End of packet: SE0, SE0, J, then release the bus.
                -- Each state sets TheNewBit at phase 3; it is driven at phase 4.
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
