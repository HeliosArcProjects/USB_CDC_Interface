library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;


entity Sync is 
generic
(
    CHAIN_LENGTH    : integer; -- 2 stage, but we can increase as per requirements
    DEFAULT_STATE   : std_logic
);
port
(
    rst     : in std_logic;
    clk     : in std_logic;
    
    din     : in std_logic;
    dout    : out std_logic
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
            SR <= din & SR(SR'left downto 1);
        end if;
    end process;


end rtl;