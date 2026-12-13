library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;


entity USB_RX_BIT_SAMPLER is
port
(
    rst             : in std_logic;
    clk_48MHz       : in std_logic;
    
    usb_se0         : in std_logic;
    usb_diff        : in std_logic;
    
    data_bit        : out std_logic;
    sample_clk      : out std_logic;
    rx_complete     : out std_logic

);
end entity;

architecture rtl of USB_RX_BIT_SAMPLER is

    type SMState_t is
    (
        IDLE,
        RECEIVING
    );

    signal usb_se0_dly1         : std_logic;
    signal usb_se0_dly2         : std_logic;
    signal usb_diff_dly1        : std_logic;
    signal usb_diff_dly2        : std_logic;
    signal usb_diff_fe          : std_logic;
    signal count                : unsigned(1 downto 0);
    signal State                : SMState_t;
    
    signal previous_line_state  : std_logic;
    signal data_bit_int         : std_logic;
    signal sample_clk_int       : std_logic;
    signal stuff_bit_detected   : std_logic;
    signal previous_6_bits      : std_logic_vector(5 downto 0);
    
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
            
            data_bit <= data_bit_int;
            sample_clk <= sample_clk_int and not(stuff_bit_detected);
            
            case State is
            
                when IDLE =>
                    count <= "00";
                    rx_complete <= '0';
                    data_bit_int <= '0';  
                    sample_clk_int <= '0';
                    previous_line_state <= '1';
                    if usb_diff_fe = '1' then
                        State <= RECEIVING;
                    end if;
                    
                    
                when RECEIVING =>
                    -- Re-align the bit timing on every line transition, so clock differences between
                    -- the host and us can only build up between transitions (at most 7 bits apart,
                    -- thanks to bit stuffing). dly1 /= dly2 means a transition has just reached dly2;
                    -- loading "11" makes the next sample (count = "00") land 2 clocks later, mid-bit.
                    if usb_diff_dly1 /= usb_diff_dly2 then
                        count <= "11";
                    else
                        count <= count + 1;
                    end if;
                    
                    sample_clk_int <= not(count(1)) and not(count(0)) and not(usb_se0_dly2);
                    
                    if count = "00" then
                    -- Do the sampling here
                        if usb_se0_dly2 = '1' then
                            State <= IDLE;
                            rx_complete <= '1';
                        end if;
                        
                        previous_line_state <= usb_diff_dly2;
                        data_bit_int <= not(usb_diff_dly2 xor previous_line_state);
                    end if;
                
                when others =>
            
            end case;
            
        end if;
    end process;
    
    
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