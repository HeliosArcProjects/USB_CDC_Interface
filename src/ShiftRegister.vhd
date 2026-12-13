library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;


entity ShiftRegister is
generic
(
    ROTATE_TO_RIGHT     : boolean;
    PEEK_INDEX          : integer;
    N                   : integer
);
port
(
    rst                 : in std_logic;
    clk                 : in std_logic;
    
    load_sr             : in std_logic;
    load_value          : in std_logic_vector(N-1 downto 0);
    
    bits_to_shift       : in integer;
    shift_sr            : in std_logic;
    
    serial_out          : out std_logic;
    peek_value          : out std_logic;
    
    all_bits_shifted    : out std_logic 
);
end entity;

architecture rtl of ShiftRegister is

    signal sr           : std_logic_vector(N-1 downto 0);
    signal bit_counter  : integer;

begin
    
    peek_value <= sr(PEEK_INDEX);

    ROTATE_SR_RIGHT : if ROTATE_TO_RIGHT = true generate
        
        serial_out <= sr(0);
        
        -- Right shift operation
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
        
        -- Left shift operation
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

