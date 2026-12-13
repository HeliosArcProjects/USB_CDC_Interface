--------------------------------------------------------------------------------
-- USBCRC16
--
-- Works out the 16-bit CRC that ends every USB data packet
-- (USB 2.0 section 8.3.5.2). It is used by USB_TX.
--
--  Polynomial   : x^16 + x^15 + x^2 + 1
--  Start value  : all ones
--  Result       : the inverse of the remainder (crc16_out = not crc16_sr)
--  Covered bits : the data field only, not SYNC, not PID
--
-- How it is fed
-- -------------
-- USB_TX shifts SYNC, PID, data out of one shift register and feeds this block
-- from a tap 16 bits ahead of the bit on the wire. So while SYNC and PID (16
-- bits) are going out, this block is already seeing the data bits. It finishes
-- 16 bit-times before the data ends, which leaves time to load the CRC into
-- the CRC shift register before it is needed.
--
-- Only the first number_of_bits msg_bit_rdy pulses after init_crc are counted
-- as data. USB_TX keeps shifting for 16 more bits after that (the tap has run
-- past the end of the data), and those pulses are ignored.
--
-- Interface
-- ---------
--  init_crc       : one-clock pulse. Resets the CRC and loads number_of_bits.
--  msg_bit        : the next message bit (sampled when msg_bit_rdy = '1').
--  msg_bit_rdy    : one-clock pulse per message bit.
--  crc16_out      : the CRC, ready to send (send bit 15 first).
--  crc16_rdy      : one-clock pulse when crc16_out first holds the final CRC.
--                   For a zero-length data field (number_of_bits = 0) it
--                   pulses straight after init_crc, with crc16_out = x"0000".
--
-- Pipeline: stage 1 counts the bits, stage 2 is the LFSR. A bit given at
-- clock n is in the LFSR at clock n+2.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity USBCRC16 is
port
(
    rst                 : in std_logic;
    clk_48MHz           : in std_logic;

    init_crc            : in std_logic;     -- Start a new CRC (one-clock pulse)
    msg_bit             : in std_logic;     -- Current message bit
    msg_bit_rdy         : in std_logic;     -- A new message bit is on msg_bit

    number_of_bits      : in integer;       -- Number of bits in the data field

    crc16_out           : out std_logic_vector(15 downto 0);    -- CRC16 result, already inverted
    crc16_rdy           : out std_logic                         -- One-clock pulse: crc16_out is final
);
end entity;


architecture rtl of USBCRC16 is

    signal crc16_sr             : std_logic_vector(15 downto 0);    -- The LFSR
    signal feedback             : std_logic;
    signal msg_bit_reg          : std_logic;                        -- Stage 1 copy of msg_bit
    signal msg_bit_rdy_reg      : std_logic;                        -- A message bit is waiting to enter the LFSR
    signal msg_bit_last_reg     : std_logic;                        -- ... and it is the last one
    signal empty_msg            : std_logic;                        -- init with number_of_bits = 0: CRC is ready straight away
    signal number_of_bits_left  : integer range 0 to 1023;          -- Message bits still to come

begin

    -- USB sends the inverse of the remainder.
    crc16_out <= not(crc16_sr);

    feedback <= msg_bit_reg xor crc16_sr(15);

    CRC:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            msg_bit_reg         <= '0';
            msg_bit_rdy_reg     <= '0';
            msg_bit_last_reg    <= '0';
            empty_msg           <= '0';
            number_of_bits_left <= 0;
            crc16_sr            <= (others => '1');
            crc16_rdy           <= '0';
        elsif rising_edge(clk_48MHz) then

            ----------------------------------------------------------------
            -- Stage 1: count the message bits.
            -- Pass a bit on to stage 2 only while message bits are left.
            ----------------------------------------------------------------
            msg_bit_reg      <= msg_bit;
            msg_bit_rdy_reg  <= '0';
            msg_bit_last_reg <= '0';
            empty_msg        <= '0';

            if init_crc = '1' then
                number_of_bits_left <= number_of_bits;
                if number_of_bits = 0 then
                    empty_msg <= '1';
                end if;
            elsif msg_bit_rdy = '1' and number_of_bits_left > 0 then
                number_of_bits_left <= number_of_bits_left - 1;
                msg_bit_rdy_reg     <= '1';
                if number_of_bits_left = 1 then
                    msg_bit_last_reg <= '1';
                end if;
            end if;

            ----------------------------------------------------------------
            -- Stage 2: the LFSR (x^16 + x^15 + x^2 + 1).
            -- The feedback bit goes into bit 0 and is XORed into the
            -- shift at the x^2 and x^15 taps.
            ----------------------------------------------------------------
            crc16_rdy <= '0';

            if init_crc = '1' then
                crc16_sr <= (others => '1');
            elsif msg_bit_rdy_reg = '1' then
                crc16_sr(0)           <= feedback;
                crc16_sr(1)           <= crc16_sr(0);
                crc16_sr(2)           <= crc16_sr(1) xor feedback;
                crc16_sr(14 downto 3) <= crc16_sr(13 downto 2);
                crc16_sr(15)          <= crc16_sr(14) xor feedback;
                crc16_rdy             <= msg_bit_last_reg;
            end if;

            if empty_msg = '1' then
                -- Zero-length data field (a ZLP): the CRC of nothing is
                -- not(x"FFFF") = x"0000", which crc16_out already shows.
                crc16_rdy <= '1';
            end if;

        end if;
    end process;

end rtl;
