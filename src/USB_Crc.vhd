library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;


entity USBCRC16 is
port
(
    rst                 : in std_logic;
    clk_48MHz           : in std_logic;
    
    init_crc            : in std_logic; -- tells us that we should initialise our LFSR
    msg_bit             : in std_logic; -- This is the current bit of the message that needs to be shifted in to our LFSR
    msg_bit_rdy         : in std_logic; -- Signals the arrival of a new message bit
    
    number_of_bits      : in integer; -- This is the number of bits in our message
    
    crc16_out           : out std_logic_vector(15 downto 0); -- CRC 16 result
    crc16_rdy           : out std_logic -- CRC 16 ready signal
    
);
end entity;


architecture rtl of USBCRC16 is

    signal crc16_sr             : std_logic_vector(15 downto 0);
    signal feedback             : std_logic;
    signal msg_bit_reg          : std_logic;
    signal msg_bit_rdy_reg      : std_logic;
    signal number_of_bits_left  : integer;

begin

    crc16_out <= not(crc16_sr);
    
    feedback <= msg_bit_reg xor crc16_sr(15);
    
    LFSR:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            msg_bit_reg <= '0';
            msg_bit_rdy_reg <= '0';
            crc16_sr <= (others => '1');
        elsif rising_edge(clk_48MHz) then
        
            msg_bit_reg <= msg_bit;
            
            msg_bit_rdy_reg <= msg_bit_rdy;
            
            if init_crc = '1' then
                crc16_sr <= (others => '1');
            elsif msg_bit_rdy_reg = '1' then
                crc16_sr(0) <= feedback;
                crc16_sr(1) <= crc16_sr(0);
                crc16_sr(2) <= crc16_sr(1) xor feedback; 
                crc16_sr(3) <= crc16_sr(2);
                crc16_sr(4) <= crc16_sr(3);
                crc16_sr(5) <= crc16_sr(4);
                crc16_sr(6) <= crc16_sr(5);
                crc16_sr(7) <= crc16_sr(6);
                crc16_sr(8) <= crc16_sr(7);
                crc16_sr(9) <= crc16_sr(8);
                crc16_sr(10) <= crc16_sr(9);
                crc16_sr(11) <= crc16_sr(10);
                crc16_sr(12) <= crc16_sr(11);
                crc16_sr(13) <= crc16_sr(12);
                crc16_sr(14) <= crc16_sr(13);
                crc16_sr(15) <= crc16_sr(14) xor feedback; 
            end if;
            
        end if;
    end process;
    
    
    BitCounter:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            number_of_bits_left <= 0;
        elsif rising_edge(clk_48MHz) then
        
            if init_crc = '1' then
                number_of_bits_left <= number_of_bits;
            elsif msg_bit_rdy = '1' then
                number_of_bits_left <= number_of_bits_left - 1;
            end if;
            
        end if;
    end process;
    
    
    CRCOutputTiming:process(rst, clk_48MHz)
    begin
        if rst = '1' then
            crc16_rdy <= '0';
        elsif rising_edge(clk_48MHz) then
        
            if number_of_bits_left = 0 then
                crc16_rdy <= '1';
            else
                crc16_rdy <= '0';
            end if;
            
        end if;
    end process;
    
    
    

end rtl;