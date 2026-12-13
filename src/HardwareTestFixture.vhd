library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;
use work.PKG_USB.all;

entity HardwareTestFixture is
port
(
    nrst        : in std_logic;
    clk_25MHz   : in std_logic;
    
    rts         : out std_logic;
    dtr         : out std_logic;
    
    usb_dp      : inout std_logic;
    usb_dm      : inout std_logic

);
end entity;

architecture rtl of HardwareTestFixture is

    type SMState_t is
    (
        SM_WAIT_FOR_DATA_FROM_PC,
        SM_TRANSMIT_DATA_TO_PC,
        SM_WAIT_FOR_FIFO_LATENCY
    );
    
    signal SMState                  : SMState_t;
    
    signal clk_48MHz                : std_logic;
    signal pll_locked               : std_logic;
    
    -- Tx Data Interface
    signal tx_fifo_wr_en            : std_logic;
    signal tx_fifo_full             : std_logic;
    signal tx_fifo_wr_data          : std_logic_vector(7 downto 0);
                                        
    -- Rx Data Interface              
    signal rx_fifo_rd_en            : std_logic;
    signal rx_fifo_empty            : std_logic;
    signal rx_fifo_rd_data          : std_logic_vector(7 downto 0);
    
    signal reset_counter            : unsigned(26 downto 0);
    signal usb_if_nrst              : std_logic;
            

begin
    
    
    PLL_inst : entity PLL
	port map
	(
		areset		=> not(nrst),
		inclk0		=> clk_25MHz,
		c0		    => clk_48MHz,
		locked		=> pll_locked
	);
    
    ResetExtender:process(pll_locked, clk_48MHz)
    begin
        if pll_locked = '0' then
            reset_counter <= (others => '0');
            usb_if_nrst <= '0'; -- We are asserting reset to the rest of the FPGA while PLL has lost lock
        elsif rising_edge(clk_48MHz) then
            usb_if_nrst <= reset_counter(reset_counter'left); -- Most significant bit of the reset_counter is the usb_if_nrst signal
            
            if reset_counter(reset_counter'left) = '0' then
                reset_counter <= reset_counter + 1;
            end if;
            
        end if;
    end process;
    
    
    USB_Device : entity USB_Top_Level
    port map
    (
        nrst                => usb_if_nrst,
        clk_48MHz           => clk_48MHz,
        
        -- Tx Data Interface
        tx_fifo_wr_en       => tx_fifo_wr_en,
        tx_fifo_full        => tx_fifo_full,
        tx_fifo_wr_data     => tx_fifo_wr_data,
        
        -- Rx Data Interface
        rx_fifo_rd_en       => rx_fifo_rd_en,
        rx_fifo_empty       => rx_fifo_empty,
        rx_fifo_rd_data     => rx_fifo_rd_data,
        
        -- UART Comm Settings
        UARTBaudRate        => open,
        UARTDataBits        => open,
        UARTStopBits        => open,
        UARTParity          => open,
        
        -- UART Control Lines
        rts                 => rts,
        dtr                 => dtr,
        
        -- UART Status Lines
        bOverrun            => '0',
        bParity             => '0',
        bFraming            => '0',
        
        -- USB data Lines
        usb_dp              => usb_dp,
        usb_dm              => usb_dm
    );


    LoopbackStatemachine:process(usb_if_nrst, clk_48MHz)
    begin
        if usb_if_nrst = '0' then
            tx_fifo_wr_en <= '0';
            rx_fifo_rd_en <= '0';
            SMState <= SM_WAIT_FOR_DATA_FROM_PC;
            tx_fifo_wr_data <= (others => '0');
        elsif rising_edge(clk_48MHz) then
            
            tx_fifo_wr_data <= rx_fifo_rd_data;
            
            case SMState is
                
                when SM_WAIT_FOR_DATA_FROM_PC =>
                    tx_fifo_wr_en <= '0';
                    rx_fifo_rd_en <= '0';
                    -- Only move a byte when there is one to read and room to write it.
                    if rx_fifo_empty = '0' and tx_fifo_full = '0' then
                        SMState <= SM_TRANSMIT_DATA_TO_PC;
                    end if;
                
                when SM_TRANSMIT_DATA_TO_PC =>
                    SMState <= SM_WAIT_FOR_FIFO_LATENCY;
                    tx_fifo_wr_en <= '1';
                    rx_fifo_rd_en <= '1';
                    
                when SM_WAIT_FOR_FIFO_LATENCY =>
                    SMState <= SM_WAIT_FOR_DATA_FROM_PC;
                    tx_fifo_wr_en <= '0';
                    rx_fifo_rd_en <= '0';
                
                when others => 
                    SMState <= SM_WAIT_FOR_DATA_FROM_PC;
            end case;
        
        end if;
    end process;


end rtl;