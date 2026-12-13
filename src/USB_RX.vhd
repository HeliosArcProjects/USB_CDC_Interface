--------------------------------------------------------------------------------
-- USB_RX
--
-- The USB receiver. It listens to D+ and D-, decodes each packet and hands the
-- whole packet over as one wide vector.
--
--   usb_dp/usb_dm --> Sync (x2) --> line state --> USB_RX_BIT_SAMPLER --> ShiftReg --> rx_message
--
-- It also detects a USB bus reset (SE0 held for longer than 2.5 us).
--
-- Layout of rx_message (bits arrive LSB first, so bit 0 is the first bit):
--
--   bits  7 downto  0 : SYNC (x"80")
--   bits 15 downto  8 : PID
--   bits 23 downto 16 : first byte after the PID
--   ...
--
--   For a token (IN/OUT/SETUP) the 11 bits after the PID are the address
--   (bits 22 downto 16) and the endpoint (bits 26 downto 23).
--
-- Bits beyond USB_BUFFER_BYTES*8 are dropped. The top level makes the buffer
-- big enough for SYNC + PID + the largest data field, so for a full data
-- packet the 2 CRC bytes are the bytes that are dropped. The CRC is not
-- checked.
--
-- Outputs:
--   rx_new_message_rdy  : one-clock pulse at the end of every packet. If the
--                         packet started with a valid SYNC, rx_message and
--                         rx_bytes_in_message have been updated in the same
--                         clock. Otherwise they still hold the previous packet.
--   rx_bytes_in_message : bytes received, counting SYNC, PID and CRC
--                         (bits received / 8, rounded down).
--   rx_receving_packet  : '1' from the first bit to the end of the packet.
--   usb_reset           : '1' while the host holds a bus reset.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.PKG_USB.all;

entity USB_RX is
generic
(
    USB_BUFFER_BYTES        : integer   -- Size of rx_message in bytes, SYNC and PID included
);
port
(
    rst                     : in std_logic;
    clk_48MHz               : in std_logic;
    usb_reset               : out std_logic;    -- '1' while the host is holding the bus in reset (SE0 > 2.5 us)

    rx_new_message_rdy      : out std_logic;    -- One-clock pulse at the end of every packet
    rx_message              : out std_logic_vector(USB_BUFFER_BYTES*8-1 downto 0);  -- The packet, SYNC in bits 7..0
    rx_bytes_in_message     : out unsigned(6 downto 0);     -- Bytes in the packet, SYNC, PID and CRC included
    rx_receving_packet      : out std_logic;    -- '1' while a packet is being received

    usb_dp                  : in std_logic;     -- USB D+
    usb_dm                  : in std_logic      -- USB D-
);
end entity;


architecture rtl of USB_RX is

    signal usb_dp_synced        : std_logic;
    signal usb_dm_synced        : std_logic;
    signal usb_rst_counter      : unsigned(6 downto 0);     -- Counts clocks of SE0 (up to 127)

    signal se0_state            : std_logic;    -- '1' = SE0 (both lines low)
    signal diff_state           : std_logic;    -- '1' = J (D+ high, D- low)
    signal data_bit             : std_logic;
    signal sample_clk           : std_logic;
    signal rx_complete          : std_logic;

    signal bits_received        : unsigned(9 downto 0);

    signal ShiftReg             : std_logic_vector(USB_BUFFER_BYTES*8-1 downto 0); -- The packet being built
    signal EnableReg            : std_logic_vector(USB_BUFFER_BYTES*8-1 downto 0); -- One-hot: which ShiftReg bit the next data bit goes into

begin

    ----------------------------------------------------------------------------
    -- Bring D+ and D- into the 48 MHz clock domain.
    ----------------------------------------------------------------------------
    SyncDP : entity work.Sync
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

    SyncDM : entity work.Sync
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

    ----------------------------------------------------------------------------
    -- Decode the line state.
    --   D+ D-
    --   1  0  : J   (diff_state = '1')
    --   0  1  : K   (diff_state = '0')
    --   0  0  : SE0 (se0_state  = '1')
    ----------------------------------------------------------------------------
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

    ----------------------------------------------------------------------------
    -- USB bus reset: SE0 for more than USB_RESET_TIME clocks (2.5 us).
    -- An end of packet is only 2 bits of SE0 (about 8 clocks), so it never
    -- triggers this. This process has no reset input, because usb_reset is
    -- what resets the rest of the design.
    ----------------------------------------------------------------------------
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


    BIT_SAMPLER : entity work.USB_RX_BIT_SAMPLER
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

    ----------------------------------------------------------------------------
    -- Build the packet.
    -- EnableReg holds a single '1' that marks where the next bit goes. It starts
    -- at bit 0 and moves up one place per bit, so the first bit received ends
    -- up in ShiftReg(0). Once the '1' has moved off the top, further bits are
    -- dropped. At the end of the packet, a valid SYNC copies ShiftReg out.
    ----------------------------------------------------------------------------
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

            -- Store the new bit at the position EnableReg points to.
            if sample_clk = '1' then
                for i in 0 to EnableReg'left loop
                    if EnableReg(i) = '1' then
                        ShiftReg(i) <= data_bit;
                    end if;
                end loop;
            end if;

            -- Move the write position up after each bit; go back to bit 0 at
            -- the end of the packet.
            if rx_complete = '1' then
                EnableReg(EnableReg'left downto 1) <= (others => '0');
                EnableReg(0) <= '1';
                bits_received <= (others => '0');
            elsif sample_clk = '1' then
                EnableReg <= EnableReg(EnableReg'left-1 downto 0)  & '0';
                bits_received <= bits_received + 1;
            end if;

            -- At the end of the packet, publish it if it started with a valid SYNC.
            if rx_complete = '1' and ShiftReg(7 downto 0) = USB_SYNC_FIELD then
                rx_bytes_in_message <= bits_received(bits_received'left downto 3);  -- bits / 8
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
