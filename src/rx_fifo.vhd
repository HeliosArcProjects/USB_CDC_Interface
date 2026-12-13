library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;

entity rx_fifo is
    generic (
        INPUT_DATA_WIDTH        : integer := 64;    -- Maximum number of bits supported by the OUT data endpoint
        DEPTH                   : integer := 256    -- Maximum number of RX bytes we can store in the RX FIFO
    );
    port
    (
        rst             : in std_logic;
        clk             : in std_logic;
        
        wr_en           : in std_logic;
        din             : in std_logic_vector(INPUT_DATA_WIDTH-1 downto 0);
        bytes           : in unsigned(6 downto 0);
        
        rd_en           : in std_logic;
        dout            : out std_logic_vector(7 downto 0);
        empty           : out std_logic;
        ready           : out std_logic   -- '1' when a full packet (INPUT_DATA_WIDTH/8 bytes) can be accepted
    );
end entity;

architecture rtl of rx_fifo is

    type SMState_Type is
    (
        SM_IDLE,
        SM_WRITE_BYTE,
        SM_CHECK_FOR_END
    );
    
    signal SMState              : SMState_Type;
    signal fifo_wr_en           : std_logic;
    signal bytes_to_write       : unsigned(6 downto 0);
    signal din_latched          : std_logic_vector(INPUT_DATA_WIDTH-1 downto 0);
    signal fifo_level           : integer range 0 to DEPTH+1;
    
begin

    SimpleFIFO : entity fifo_simple
    generic map(
        DATA_WIDTH  => 8, -- This is the width of a single element stored in the FIFO
        DEPTH       => DEPTH -- This is how many elements the FIFO buffer can store.
    )
    port map(
        rst         => rst,
        clk         => clk,

        wr_en       => fifo_wr_en,
        din         => din_latched(7 downto 0),
        full        => open, 
        
        rd_en       => rd_en,
        dout        => dout, 
        empty       => empty,
        level       => fifo_level
    );


    RxFIFOStateMachine:process(rst, clk)
    begin
        if rst = '1' then
            SMState <= SM_IDLE;
            fifo_wr_en <= '0';
            din_latched <= (others => '0');
            bytes_to_write <= (others => '0');
        elsif rising_edge(clk) then
            
            if wr_en = '1' then
                din_latched <= din;
            elsif fifo_wr_en = '1' then
                din_latched <= x"00" & din_latched(INPUT_DATA_WIDTH-1 downto 8);
            end if;
        
            case SMState is
                when SM_IDLE =>
                    fifo_wr_en <= '0';
                    bytes_to_write <= bytes;
                    
                    -- '1' when idle and there is room for a full packet (INPUT_DATA_WIDTH/8 bytes).
                    if (DEPTH - fifo_level) >= (INPUT_DATA_WIDTH/8) then
                        ready <= '1';
                    else
                        ready <= '0';
                    end if;
            
                    if wr_en = '1' and bytes /= 0 then
                        SMState <= SM_WRITE_BYTE;
                    end if;
                    
                when SM_WRITE_BYTE =>
                    SMState <= SM_CHECK_FOR_END;
                    fifo_wr_en <= '1';
                    bytes_to_write <= bytes_to_write - 1;
                    
                when SM_CHECK_FOR_END =>
                    fifo_wr_en <= '0';
                    if bytes_to_write = 0 then
                        SMState <= SM_IDLE;
                    else
                        SMState <= SM_WRITE_BYTE;
                    end if;
                
                when others => SMState <= SM_IDLE;
            end case;
        
        end if;
    end process;


end rtl;