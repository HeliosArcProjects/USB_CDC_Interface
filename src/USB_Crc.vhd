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
    signal msg_bit_rdy_reg      : std_logic;                -- a message bit is waiting to enter the LFSR
    signal msg_bit_last_reg     : std_logic;                -- ... and it is the last one
    signal empty_msg            : std_logic;                -- init with number_of_bits = 0: CRC is ready straight away
    signal number_of_bits_left  : integer range 0 to 1023;

begin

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
            -- Only the first number_of_bits shifts are message bits. The
            -- remaining shifts (sync and PID going out after the 16-bit
            -- look-ahead has run past the data) are ignored.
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
            -- crc16_rdy is a one-cycle pulse, high in the cycle in which
            -- crc16_out first holds the final CRC.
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
                -- Zero-length message (ZLP or handshake): the CRC of nothing is not(x"FFFF") = x"0000".
                crc16_rdy <= '1';
            end if;
            
        end if;
    end process;

end rtl;