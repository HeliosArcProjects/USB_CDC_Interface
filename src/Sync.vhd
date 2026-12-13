--------------------------------------------------------------------------------
-- Sync
--
-- A chain of flip-flops that brings an asynchronous input (here a USB data
-- line) into the clk domain. The first flip-flop may go metastable; the extra
-- stages give it a full clock period to settle before anything uses it.
--
--      din --> SR(left) --> ... --> SR(0) --> dout
--
-- CHAIN_LENGTH  : number of flip-flops (2 is the usual choice).
-- DEFAULT_STATE : value loaded into every stage while rst = '1'.
--
-- Latency: dout follows din CHAIN_LENGTH clocks later.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity Sync is
generic
(
    CHAIN_LENGTH    : integer;      -- Number of flip-flops in the chain (2 or more)
    DEFAULT_STATE   : std_logic     -- Value of every stage while in reset
);
port
(
    rst             : in std_logic;
    clk             : in std_logic;

    din             : in std_logic;     -- Asynchronous input
    dout            : out std_logic     -- Synchronised output
);
end entity;

architecture rtl of Sync is

    signal SR : std_logic_vector(CHAIN_LENGTH-1 downto 0);

begin

    dout <= SR(0);

    Sync_process:process(rst, clk)
    begin
        if rst = '1' then
            SR <= (others => DEFAULT_STATE);
        elsif rising_edge(clk) then
            -- New samples enter at the top and move down one stage per clock.
            SR <= din & SR(SR'left downto 1);
        end if;
    end process;

end rtl;
