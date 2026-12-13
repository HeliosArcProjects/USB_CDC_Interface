--------------------------------------------------------------------------------
-- tx_fifo
--
-- Buffers the data the user logic wants to send to the host (EP1 IN), and
-- packs it into USB-sized packets.
--
-- Write side (user logic): one byte at a time, like a normal FIFO. Put the
-- byte on din and pulse wr_en. Do not write while full = '1'.
--
-- Read side (USB_Top_Level): a whole packet at once.
--   empty      : '0' when a packet is ready on dout.
--   dout       : the packet, first byte in bits 7..0. Bytes above valid_bits
--                are padding (don't care).
--   valid_bits : number of real data bits in dout (8 x number of bytes).
--   rd_en      : pulse once the host has received the packet (ACKed it). The
--                block then starts building the next packet.
--
-- How it works: as soon as the byte FIFO holds anything, the state machine
-- moves bytes into shift_reg until it is full (OUTPUT_DATA_WIDTH bits) or the
-- byte FIFO runs dry. Then it pads shift_reg so the first byte ends up in
-- bits 7..0, and offers the packet on dout. So a packet holds whatever had
-- been written when packing started, up to a full packet.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tx_fifo is
generic (
    OUTPUT_DATA_WIDTH   : integer   := 64;  -- Width of dout: the largest IN packet, in bits
    DEPTH               : integer   := 256  -- Bytes the byte FIFO can hold (a power of 2)
);
port(
    rst                 : in std_logic;
    clk                 : in std_logic;

    wr_en               : in std_logic;     -- Write din into the FIFO
    din                 : in std_logic_vector(7 downto 0);
    full                : out std_logic;    -- '1' when no space is left

    rd_en               : in std_logic;     -- The packet on dout has been sent: build the next one
    dout                : out std_logic_vector(OUTPUT_DATA_WIDTH-1 downto 0);   -- Packet, first byte in bits 7..0
    valid_bits          : out unsigned(9 downto 0);                             -- Real data bits in dout
    empty               : out std_logic     -- '1' when no packet is ready
);
end entity;

architecture rtl of tx_fifo Is

    type SMState_type is
    (
        SM_IDLE,                    -- Wait for a byte
        SM_GET_DATA_1,              -- Read a byte from the byte FIFO
        SM_GET_DATA_2,              -- Byte is now in shift_reg
        SM_CHECK_SHIFT_REG_FULL,    -- Packet full, byte FIFO empty, or get another byte?
        SM_ADD_PADDING,             -- Shift padding in until the first byte is in bits 7..0
        SM_WAIT_FOR_USB_TRANSMIT    -- Packet ready: wait for rd_en
    );

    signal SMState              : SMState_type;
    signal pad_en               : std_logic;        -- Shift a padding byte into shift_reg
    signal fifo_rd_en           : std_logic;
    signal fifo_rd_empty        : std_logic;
    signal fifo_rd_data         : std_logic_vector(7 downto 0);

    signal shift_reg            : std_logic_vector(OUTPUT_DATA_WIDTH-1 downto 0);  -- The packet being built
    signal valid_bits_int       : unsigned(9 downto 0);     -- Bits shifted into shift_reg so far (data + padding)


begin

    dout <= shift_reg;

    SimpleFIFO : entity work.fifo_simple
    generic map (
        DATA_WIDTH  => 8,
        DEPTH       => DEPTH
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

            -- New bytes enter shift_reg at the top and move down, so after
            -- OUTPUT_DATA_WIDTH/8 shifts the first byte is in bits 7..0.
            -- A padding shift copies in whatever is on fifo_rd_data; its value
            -- does not matter, because valid_bits excludes it.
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
                    fifo_rd_en <= '1';      -- Next clock: shift the byte in and remove it from the byte FIFO
                    valid_bits_int <= valid_bits_int + 8;

                when SM_GET_DATA_2 =>
                    SMState <= SM_CHECK_SHIFT_REG_FULL;
                    fifo_rd_en <= '0';
                    valid_bits <= valid_bits_int;   -- Data bits only; padding is not counted

                when SM_CHECK_SHIFT_REG_FULL =>
                    if valid_bits_int = OUTPUT_DATA_WIDTH then
                        -- shift_reg is full. Any further bytes wait for the next packet.
                        SMState <= SM_WAIT_FOR_USB_TRANSMIT;
                    elsif fifo_rd_empty = '1' then
                        -- shift_reg has room, but the byte FIFO is empty: send what we have.
                        SMState <= SM_ADD_PADDING;
                    else
                        -- More bytes are waiting and there is room: get the next one.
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
