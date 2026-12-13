library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity fifo_simple is
generic (
    DATA_WIDTH  : integer := 8; -- This is the width of a single element stored in the FIFO
    DEPTH       : integer := 16 -- This is how many elements the FIFO buffer can store.
);
port(
    rst         : in std_logic;
    clk         : in std_logic;

    wr_en       : in std_logic; -- Asserted when we are writing data into the FIFO buffer
    din         : in std_logic_vector(DATA_WIDTH-1 downto 0);
    full        : out std_logic; -- Asserted when there is no more space left in the FIFO buffer
    
    rd_en       : in std_logic; -- Asserted when we have read a data item from the FIFO
    dout        : out std_logic_vector(DATA_WIDTH-1 downto 0);
    empty       : out std_logic; -- Is asserted if there are no items in the FIFO
    level       : out integer range 0 to DEPTH+1   -- number of items currently in the FIFO
);
end entity;

architecture rtl of fifo_simple is

    constant ADDRESS_BITS           : integer       := integer(ceil(log2(real(DEPTH))));
   
    type ram_t is array (0 to DEPTH-1) of std_logic_vector(DATA_WIDTH-1 downto 0);
    
    signal ram                      : ram_t := (others => (others => '0'));
    
    signal wptr                     : unsigned(ADDRESS_BITS-1 downto 0); -- Is the location where we will be writing the next element
    signal rptr                     : unsigned(ADDRESS_BITS-1 downto 0); -- Is the location where we are reading the current element
    signal count                    : integer range 0 to DEPTH+1; -- Represents the number of items in our buffer
    signal fifo_level               : integer range 0 to DEPTH+1;
    
begin
    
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
             
                -- Read Operation
                dout <= ram(to_integer(rptr));
                if rd_en = '1' then
                    rptr <= rptr + 1;
                end if;
                
                
                if wr_en = '1' and rd_en = '0' then
                    count <= count + 1;
                elsif rd_en = '1' and wr_en = '0' then 
                    count <= count - 1;
                end if;
             
            end if;
        end if;    
    end process;

end rtl;
