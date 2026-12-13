--------------------------------------------------------------------------------
-- fifo_simple
--
-- A basic synchronous FIFO: a RAM plus a write pointer, a read pointer and a
-- count of how many items are stored.
--
-- Write : put the item on din and pulse wr_en for one clock. Do not write
--         while full = '1' (nothing stops an overflow).
-- Read  : dout always shows the oldest item (a "show-ahead" FIFO). Use it,
--         then pulse rd_en for one clock to remove it. Do not read while
--         empty = '1'.
--
-- dout is registered, so it lags one clock behind the read pointer:
--   * after a write into an empty FIFO, empty goes low one clock before the
--     new item is on dout;
--   * after rd_en, dout shows the next item two clocks later.
-- Users should allow for this (rx_fifo, tx_fifo and the test fixture do).
--
-- DEPTH must be a power of 2, because the pointers simply wrap round.
-- This block uses a synchronous reset; the rest of the design uses
-- asynchronous resets.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity fifo_simple is
generic (
    DATA_WIDTH  : integer := 8;     -- Width of one item, in bits
    DEPTH       : integer := 16     -- Number of items the FIFO can hold (a power of 2)
);
port(
    rst         : in std_logic;     -- Synchronous reset
    clk         : in std_logic;

    wr_en       : in std_logic;     -- Write din into the FIFO
    din         : in std_logic_vector(DATA_WIDTH-1 downto 0);
    full        : out std_logic;    -- '1' when no space is left

    rd_en       : in std_logic;     -- Remove the item on dout
    dout        : out std_logic_vector(DATA_WIDTH-1 downto 0);  -- Oldest item
    empty       : out std_logic;    -- '1' when the FIFO holds nothing
    level       : out integer range 0 to DEPTH+1    -- Number of items currently in the FIFO
);
end entity;

architecture rtl of fifo_simple is

    constant ADDRESS_BITS           : integer       := integer(ceil(log2(real(DEPTH))));

    type ram_t is array (0 to DEPTH-1) of std_logic_vector(DATA_WIDTH-1 downto 0);

    signal ram                      : ram_t := (others => (others => '0'));

    signal wptr                     : unsigned(ADDRESS_BITS-1 downto 0); -- Where the next item will be written
    signal rptr                     : unsigned(ADDRESS_BITS-1 downto 0); -- Where the oldest item is
    signal count                    : integer range 0 to DEPTH+1;        -- Number of items stored

begin

    assert 2**ADDRESS_BITS = DEPTH
        report "fifo_simple: DEPTH must be a power of 2"
        severity failure;

    full <= '1' when count = DEPTH else '0';
    empty <= '1' when count = 0 else '0';
    level <= count;

    FIFO:process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                wptr <= (others => '0');
                rptr <= (others => '0');
                count <= 0;
                dout <= (others => '0');
            else
                -- Write
                if wr_en = '1' then
                    ram(to_integer(wptr)) <= din;
                    wptr <= wptr + 1;
                end if;

                -- Read: dout follows the read pointer every clock (show-ahead).
                dout <= ram(to_integer(rptr));
                if rd_en = '1' then
                    rptr <= rptr + 1;
                end if;

                -- Item count. A read and a write in the same clock cancel out.
                if wr_en = '1' and rd_en = '0' then
                    count <= count + 1;
                elsif rd_en = '1' and wr_en = '0' then
                    count <= count - 1;
                end if;

            end if;
        end if;
    end process;

end rtl;
