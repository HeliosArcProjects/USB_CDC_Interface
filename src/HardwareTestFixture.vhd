--------------------------------------------------------------------------------
-- HardwareTestFixture
--
-- Top level for testing the USB CDC device on the FPGA board. It is a loopback:
-- every byte the PC sends to the virtual COM port is sent straight back.
-- Open the COM port in a terminal program and whatever you type is echoed.
--
--   clk_25MHz --> PLL --> clk_48MHz
--   PC --> USB_Top_Level RX FIFO --> LoopbackStatemachine --> TX FIFO --> PC
--
-- Reset: the USB device is held in reset until the PLL has locked, and then
-- for 2^26 clocks more (about 1.4 s at 48 MHz). This gives the clock time to
-- settle before the device starts talking on the bus.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.PKG_USB.all;

entity HardwareTestFixture is
port
(
    nrst        : in std_logic;         -- Board reset, active low
    clk_25MHz   : in std_logic;         -- Board oscillator

    rts         : out std_logic;        -- RTS from the PC (e.g. to an LED)
    dtr         : out std_logic;        -- DTR from the PC (e.g. to an LED)

    usb_dp      : inout std_logic;
    usb_dm      : inout std_logic

);
end entity;

architecture rtl of HardwareTestFixture is

    type SMState_t is
    (
        SM_WAIT_FOR_DATA_FROM_PC,   -- Wait for a byte in the RX FIFO and room in the TX FIFO
        SM_TRANSMIT_DATA_TO_PC,     -- Copy one byte: RX FIFO -> TX FIFO
        SM_WAIT_FOR_FIFO_LATENCY    -- Give the RX FIFO time to show its next byte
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
    signal usb_if_nrst              : std_logic;    -- Reset for the USB device and the loopback, active low


begin

    -- 25 MHz in, 48 MHz out (Quartus PLL IP).
    PLL_inst : entity work.PLL
    port map
    (
        areset      => not(nrst),
        inclk0      => clk_25MHz,
        c0          => clk_48MHz,
        locked      => pll_locked
    );

    -- Hold reset while the PLL is unlocked, then for 2^26 more clocks.
    ResetExtender:process(pll_locked, clk_48MHz)
    begin
        if pll_locked = '0' then
            reset_counter <= (others => '0');
            usb_if_nrst <= '0';
        elsif rising_edge(clk_48MHz) then
            usb_if_nrst <= reset_counter(reset_counter'left); -- Released when the counter's top bit sets

            if reset_counter(reset_counter'left) = '0' then
                reset_counter <= reset_counter + 1;
            end if;

        end if;
    end process;


    USB_Device : entity work.USB_Top_Level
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

        -- UART Comm Settings: not needed for a loopback
        UARTBaudRate        => open,
        UARTDataBits        => open,
        UARTStopBits        => open,
        UARTParity          => open,

        -- UART Control Lines
        rts                 => rts,
        dtr                 => dtr,

        -- UART Status Lines: no UART here, so no errors to report
        bOverrun            => '0',
        bParity             => '0',
        bFraming            => '0',

        -- USB data Lines
        usb_dp              => usb_dp,
        usb_dm              => usb_dm
    );

    ----------------------------------------------------------------------------
    -- Loopback: copy each byte from the RX FIFO to the TX FIFO.
    --
    -- tx_fifo_wr_data is a copy of rx_fifo_rd_data, one clock late. In
    -- SM_TRANSMIT_DATA_TO_PC we write that copy into the TX FIFO and remove
    -- the byte from the RX FIFO in the same clock. The RX FIFO's dout then
    -- needs two clocks to show the next byte, so SM_WAIT_FOR_FIFO_LATENCY
    -- and SM_WAIT_FOR_DATA_FROM_PC give it that time before the next copy.
    ----------------------------------------------------------------------------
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
                    tx_fifo_wr_en <= '1';   -- Write the byte into the TX FIFO ...
                    rx_fifo_rd_en <= '1';   -- ... and remove it from the RX FIFO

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
