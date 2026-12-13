--------------------------------------------------------------------------------
-- USB_RX_BIT_SAMPLER
--
-- Turns the line state of the USB bus into a stream of data bits.
--
-- Full speed USB runs at 12 Mbit/s, so at 48 MHz each bit lasts 4 clocks.
-- This block:
--   1. waits for the J -> K transition at the start of the SYNC field,
--   2. samples the line once per bit, near the middle of the bit,
--      re-aligning on every line transition so the host's clock and ours
--      cannot drift apart,
--   3. NRZI-decodes each sample (no change = '1', change = '0'),
--   4. drops the stuff bits (a '0' the sender inserts after six '1's), and
--   5. ends the packet when it samples SE0 (the end-of-packet signal).
--
-- Inputs (from USB_RX, already synchronised and registered):
--   usb_diff : '1' = J (D+ high, D- low), '0' = K (or SE0)
--   usb_se0  : '1' = SE0, both lines low
--
-- Outputs:
--   data_bit    : the decoded bit. Valid when sample_clk = '1'.
--   sample_clk  : one-clock pulse per data bit. It does not pulse for a stuff
--                 bit or for the SE0 at the end of the packet.
--   rx_complete : one-clock pulse when the end of packet (SE0) is seen.
--
-- Bit timing in RECEIVING (count runs 00, 01, 10, 11, 00, ...):
--   count = "00" : sample usb_diff_dly2.
--   A transition on the line reloads count with "11" so the next sample lands
--   2 clocks after the transition reaches usb_diff_dly1, near the middle of the
--   4-clock bit. Bit stuffing guarantees a transition at least every 7 bits,
--   so the timing error can never build up to a whole bit.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity USB_RX_BIT_SAMPLER is
port
(
    rst             : in std_logic;
    clk_48MHz       : in std_logic;

    usb_se0         : in std_logic;     -- '1' = SE0 (both lines low)
    usb_diff        : in std_logic;     -- '1' = J, '0' = K

    data_bit        : out std_logic;    -- Decoded data bit
    sample_clk      : out std_logic;    -- data_bit is valid (one-clock pulse per bit)
    rx_complete     : out std_logic     -- End of packet seen (one-clock pulse)
);
end entity;

architecture rtl of USB_RX_BIT_SAMPLER is

    type SMState_t is
    (
        IDLE,           -- Waiting for the start of a packet
        RECEIVING       -- Sampling bits until SE0
    );

    -- Delayed copies of the inputs, used for edge detection and sampling
    signal usb_se0_dly1         : std_logic;
    signal usb_se0_dly2         : std_logic;
    signal usb_diff_dly1        : std_logic;
    signal usb_diff_dly2        : std_logic;
    signal usb_diff_fe          : std_logic;                    -- Falling edge of usb_diff (J -> K)

    signal count                : unsigned(1 downto 0);         -- Position within the current bit (4 clocks per bit)
    signal State                : SMState_t;

    signal previous_line_state  : std_logic;                    -- Line state at the previous sample, for NRZI decoding
    signal data_bit_int         : std_logic;
    signal sample_clk_int       : std_logic;                    -- Pulses for every bit, including stuff bits
    signal stuff_bit_detected   : std_logic;                    -- The last six bits were all '1': the next bit is a stuff bit
    signal previous_6_bits      : std_logic_vector(5 downto 0); -- The last six decoded bits

begin


    SampleBits:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            State <= IDLE;
            usb_diff_dly1 <= '1';
            usb_diff_dly2 <= '1';
            usb_diff_fe <= '0';
            count <= "00";

            data_bit <= '0';
            sample_clk <= '0';

            data_bit_int <= '0';
            sample_clk_int <= '0';

            rx_complete <= '0';
            usb_se0_dly1 <= '0';
            usb_se0_dly2 <= '0';

            previous_line_state <= '0';
        elsif rising_edge(clk_48MHz) then
            usb_diff_dly1 <= usb_diff;
            usb_diff_dly2 <= usb_diff_dly1;
            usb_diff_fe <= usb_diff_dly2 and not(usb_diff_dly1);

            usb_se0_dly1 <= usb_se0;
            usb_se0_dly2 <= usb_se0_dly1;

            -- Output stage: pass every bit on except stuff bits.
            data_bit <= data_bit_int;
            sample_clk <= sample_clk_int and not(stuff_bit_detected);

            case State is

                when IDLE =>
                    count <= "00";
                    rx_complete <= '0';
                    data_bit_int <= '0';
                    sample_clk_int <= '0';
                    previous_line_state <= '1';     -- The bus idles in J
                    -- The first bit of SYNC is a K, so a J -> K edge starts a packet.
                    if usb_diff_fe = '1' then
                        State <= RECEIVING;
                    end if;


                when RECEIVING =>
                    -- Re-align the bit timing on every line transition (see the header).
                    if usb_diff_dly1 /= usb_diff_dly2 then
                        count <= "11";
                    else
                        count <= count + 1;
                    end if;

                    -- One pulse per bit, but none for the SE0 at the end of the packet.
                    sample_clk_int <= not(count(1)) and not(count(0)) and not(usb_se0_dly2);

                    if count = "00" then
                        -- Sample point
                        if usb_se0_dly2 = '1' then
                            -- End of packet
                            State <= IDLE;
                            rx_complete <= '1';
                        end if;

                        -- NRZI decode: no change from the previous bit = '1', a change = '0'.
                        previous_line_state <= usb_diff_dly2;
                        data_bit_int <= not(usb_diff_dly2 xor previous_line_state);
                    end if;

                when others =>

            end case;

        end if;
    end process;


    -- Bit unstuffing. After six '1's in a row the sender always inserts a '0'.
    -- Keep the last six bits (stuff bits included). When they are all '1',
    -- stuff_bit_detected masks the sample_clk pulse of the next bit.
    StuffBitDetect:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            previous_6_bits <= (others => '0');
            stuff_bit_detected <= '0';
        elsif rising_edge(clk_48MHz) then

            if rx_complete = '1' then
                previous_6_bits <= (others => '0');
            elsif sample_clk_int = '1' then
                previous_6_bits <= data_bit_int & previous_6_bits(5 downto 1);
            end if;

            if previous_6_bits = "111111" then
                stuff_bit_detected <= '1';
            else
                stuff_bit_detected <= '0';
            end if;

        end if;
    end process;


end rtl;
