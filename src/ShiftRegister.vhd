--------------------------------------------------------------------------------
-- ShiftRegister
--
-- An N-bit register that is loaded in parallel and then read out one bit at a
-- time. USB_TX uses two of these: one for the packet (SYNC + PID + data) and
-- one for the 16-bit CRC.
--
--  ROTATE_TO_RIGHT = true  : serial_out = sr(0); each shift moves the bits one
--                            place towards bit 0, so the LSB goes out first
--                            (USB sends packet bytes LSB first).
--  ROTATE_TO_RIGHT = false : serial_out = sr(N-1); each shift moves the bits one
--                            place towards bit N-1, so the MSB goes out first
--                            (USB sends the CRC16 MSB first).
--
-- The register rotates rather than shifts (the bit that leaves one end comes
-- back in at the other). That makes no difference here, because only the first
-- bits_to_shift bits are ever used.
--
--  peek_value       : sr(PEEK_INDEX). Lets the user look at a bit that is still
--                     PEEK_INDEX places away from serial_out.
--  all_bits_shifted : '1' once bits_to_shift shifts have happened since the
--                     last load. Registered, so it is one clock late: it goes
--                     high in the clock after the last shift.
--
-- Usage: pulse load_sr for one clock with load_value and bits_to_shift valid.
-- Then pulse shift_sr once per bit. serial_out shows the current bit; it moves
-- to the next bit on the clock edge where shift_sr = '1'.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ShiftRegister is
generic
(
    ROTATE_TO_RIGHT     : boolean;  -- true: LSB first, false: MSB first
    PEEK_INDEX          : integer;  -- Bit of the register shown on peek_value
    N                   : integer   -- Register width in bits
);
port
(
    rst                 : in std_logic;
    clk                 : in std_logic;

    load_sr             : in std_logic;                         -- Load load_value and bits_to_shift
    load_value          : in std_logic_vector(N-1 downto 0);

    bits_to_shift       : in integer;                           -- How many bits will be sent out
    shift_sr            : in std_logic;                         -- Move on to the next bit

    serial_out          : out std_logic;                        -- The current bit
    peek_value          : out std_logic;                        -- sr(PEEK_INDEX)

    all_bits_shifted    : out std_logic                         -- '1' when bits_to_shift bits have been shifted
);
end entity;

architecture rtl of ShiftRegister is

    signal sr           : std_logic_vector(N-1 downto 0);
    signal bit_counter  : integer;      -- Shifts still to do

begin

    peek_value <= sr(PEEK_INDEX);

    ROTATE_SR_RIGHT : if ROTATE_TO_RIGHT = true generate

        serial_out <= sr(0);

        -- Rotate right: sr(0) goes out first.
        ShiftRegProcess:process(rst, clk)
        begin
            if rst = '1' then
                sr <= (others => '0');
            elsif rising_edge(clk) then
                if load_sr = '1' then
                    sr <= load_value;
                elsif shift_sr = '1' then
                    sr <= sr(0) & sr(sr'left downto 1);
                end if;
            end if;
        end process;

    else generate

        serial_out <= sr(sr'left);

        -- Rotate left: sr(N-1) goes out first.
        ShiftRegProcess:process(rst, clk)
        begin
            if rst = '1' then
                sr <= (others => '0');
            elsif rising_edge(clk) then
                if load_sr = '1' then
                    sr <= load_value;
                elsif shift_sr = '1' then
                    sr <= sr(sr'left-1 downto 0) & sr(sr'left);
                end if;
            end if;
        end process;

    end generate;


    -- Count the shifts down from bits_to_shift to 0.
    CountTheBits:process(rst, clk)
    begin
        if rst = '1' then
            bit_counter <= 0;
            all_bits_shifted <= '0';
        elsif rising_edge(clk) then

            if load_sr = '1' then
                bit_counter <= bits_to_shift;
            elsif shift_sr = '1' then
                bit_counter <= bit_counter - 1;
            end if;

            if bit_counter = 0 then
                all_bits_shifted <= '1';
            else
                all_bits_shifted <= '0';
            end if;
        end if;
    end process;

end rtl;
