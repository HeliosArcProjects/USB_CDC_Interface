library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;

entity tx_fifo is
generic (
    OUTPUT_DATA_WIDTH   : integer   := 64; -- Maximum number of bits supported by IN bulk data endpoint
    DEPTH               : integer   := 256 -- Maximum number of TX bytes we can store in the FIFO
);
port(
    rst                 : in std_logic;
    clk                 : in std_logic;

    wr_en               : in std_logic; -- Asserted when we are writing data into the FIFO buffer
    din                 : in std_logic_vector(7 downto 0);
    full                : out std_logic; -- Asserted when there is no more space left in the FIFO buffer
    
    rd_en               : in std_logic; -- Asserted when we have read a data item from the FIFO
    dout                : out std_logic_vector(OUTPUT_DATA_WIDTH-1 downto 0);
    valid_bits          : out unsigned(9 downto 0);
    empty               : out std_logic -- Is asserted if there are no items in the FIFO
);
end entity;

architecture rtl of tx_fifo Is

    type SMState_type is
    (
        SM_IDLE,
        SM_GET_DATA_1,
        SM_GET_DATA_2,
        SM_CHECK_SHIFT_REG_FULL,
        SM_ADD_PADDING,
        SM_WAIT_FOR_USB_TRANSMIT
    );

    signal SMState              : SMState_type;
    signal pad_en               : std_logic;
    signal fifo_rd_en           : std_logic;
    signal fifo_rd_empty        : std_logic;
    signal fifo_rd_data         : std_logic_vector(7 downto 0);
    
    signal shift_reg            : std_logic_vector(OUTPUT_DATA_WIDTH-1 downto 0);
    signal valid_bits_int       : unsigned(9 downto 0);
    

begin
    
    dout <= shift_reg;

    SimpleFIFO : entity fifo_simple
    generic map (
        DATA_WIDTH  => 8, -- This is the width of a single element stored in the FIFO
        DEPTH       => DEPTH -- This is how many elements the FIFO buffer can store.
    )
    port map(
        rst         => rst,
        clk         => clk,
                    
        wr_en       => wr_en,
        din         => din,
        full        => full,
                    
        rd_en       => fifo_rd_en,
        dout        => fifo_rd_data,
        empty       => fifo_rd_empty,
        level       => open
    );

    TxStateMachine:process(rst, clk)
    begin
        if rst = '1' then
            SMState <= SM_IDLE;
            empty <= '1';
            fifo_rd_en <= '0';
            pad_en <= '0';
            valid_bits <= (others => '0');
            valid_bits_int <= (others => '0');
            shift_reg <= (others => '0');
        elsif rising_edge(clk) then
        
            if fifo_rd_en = '1' or pad_en = '1' then
                shift_reg <= fifo_rd_data & shift_reg(shift_reg'left downto 8);
            end if;
        
            case SMState is
                
                when SM_IDLE =>
                    empty <= '1';
                    fifo_rd_en <= '0';
                    valid_bits_int <= (others => '0');
                    if fifo_rd_empty = '0' then
                        SMState <= SM_GET_DATA_1;
                    end if;
                
                when SM_GET_DATA_1 =>
                    SMState <= SM_GET_DATA_2;
                    fifo_rd_en <= '1';
                    valid_bits_int <= valid_bits_int + 8;
                
                when SM_GET_DATA_2 =>
                    SMState <= SM_CHECK_SHIFT_REG_FULL;
                    fifo_rd_en <= '0';
                    valid_bits <= valid_bits_int;
                
                when SM_CHECK_SHIFT_REG_FULL =>
                    if valid_bits_int = OUTPUT_DATA_WIDTH then
                    -- We have used up all the bytes in the shift register and there is no more space left in the shift register
                    -- even though there may still be data in the simple FIFO.
                        SMState <= SM_WAIT_FOR_USB_TRANSMIT;
                    elsif fifo_rd_empty = '1' then
                    -- The shift register still has some space to store more data bytes.
                    -- The Simple FIFO is empty. 
                        SMState <= SM_ADD_PADDING;
                    else
                    -- We still have tx data in the simple FIFO because the fifo_rd_empty signal is still clear ('0')
                        SMState <= SM_GET_DATA_1;
                    end if;
                
                when SM_ADD_PADDING =>
                    if valid_bits_int = OUTPUT_DATA_WIDTH then
                        SMState <= SM_WAIT_FOR_USB_TRANSMIT;
                        pad_en <= '0';
                    else
                        pad_en <= '1';
                        valid_bits_int <= valid_bits_int + 8;
                    end if;
                
                when SM_WAIT_FOR_USB_TRANSMIT =>
                    empty <= '0';
                    if rd_en = '1' then
                        SMState <= SM_IDLE;
                    end if;
                
                when others => SMState <= SM_IDLE;
                    
            end case;
            
        end if;
    end process;
    

end rtl;
