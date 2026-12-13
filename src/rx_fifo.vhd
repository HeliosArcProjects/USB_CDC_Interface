--------------------------------------------------------------------------------
-- rx_fifo
--
-- Buffers the data the host sends to the device (EP1 OUT) until the user logic
-- reads it.
--
-- USB delivers a whole packet at once: up to INPUT_DATA_WIDTH/8 bytes on din,
-- first byte in bits 7..0. This block writes those bytes, one at a time, into
-- a byte-wide fifo_simple. The user logic reads them out one byte at a time.
--
-- Write side (USB_Top_Level):
--   Put the packet on din and the number of valid bytes on bytes, then pulse
--   wr_en for one clock. The packet is copied into the FIFO over the next
--   2 clocks per byte. Only write when ready = '1'.
--
-- ready : '1' when there is room for a full packet (INPUT_DATA_WIDTH/8 bytes).
--         It is only updated while the block is idle. USB_Top_Level uses it to
--         decide whether to accept an OUT packet or answer NAK.
--
-- Read side (user logic): see fifo_simple. dout shows the oldest byte; pulse
-- rd_en to remove it.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity rx_fifo is
    generic (
        INPUT_DATA_WIDTH        : integer := 64;    -- Width of din: the largest OUT packet, in bits
        DEPTH                   : integer := 256    -- Bytes the FIFO can hold (a power of 2)
    );
    port
    (
        rst             : in std_logic;
        clk             : in std_logic;

        wr_en           : in std_logic;                                     -- Store the packet on din
        din             : in std_logic_vector(INPUT_DATA_WIDTH-1 downto 0); -- Packet data, first byte in bits 7..0
        bytes           : in unsigned(6 downto 0);                          -- Number of valid bytes on din

        rd_en           : in std_logic;                     -- Remove the byte on dout
        dout            : out std_logic_vector(7 downto 0); -- Oldest byte
        empty           : out std_logic;                    -- '1' when there are no bytes to read
        ready           : out std_logic                     -- '1' when a full packet (INPUT_DATA_WIDTH/8 bytes) can be accepted
    );
end entity;

architecture rtl of rx_fifo is

    type SMState_Type is
    (
        SM_IDLE,            -- Waiting for a packet
        SM_WRITE_BYTE,      -- Write the byte in din_latched(7 downto 0)
        SM_CHECK_FOR_END    -- More bytes to write?
    );

    signal SMState              : SMState_Type;
    signal fifo_wr_en           : std_logic;
    signal bytes_to_write       : unsigned(6 downto 0);
    signal din_latched          : std_logic_vector(INPUT_DATA_WIDTH-1 downto 0);   -- Copy of the packet; shifts down one byte per write
    signal fifo_level           : integer range 0 to DEPTH+1;

begin

    SimpleFIFO : entity work.fifo_simple
    generic map(
        DATA_WIDTH  => 8,
        DEPTH       => DEPTH
    )
    port map(
        rst         => rst,
        clk         => clk,

        wr_en       => fifo_wr_en,
        din         => din_latched(7 downto 0),
        full        => open,                    -- Not needed: ready stops us writing when there is no room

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
            ready <= '0';
        elsif rising_edge(clk) then

            -- Latch the packet, then move it down one byte each time a byte is
            -- written, so the next byte is always in bits 7..0.
            if wr_en = '1' then
                din_latched <= din;
            elsif fifo_wr_en = '1' then
                din_latched <= x"00" & din_latched(INPUT_DATA_WIDTH-1 downto 8);
            end if;

            case SMState is
                when SM_IDLE =>
                    fifo_wr_en <= '0';
                    bytes_to_write <= bytes;

                    -- '1' when there is room for a full packet (INPUT_DATA_WIDTH/8 bytes).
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
