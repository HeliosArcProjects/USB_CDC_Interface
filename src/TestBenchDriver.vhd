--------------------------------------------------------------------------------
-- TestBenchDriver
--
-- Simulation only. Plays the part of the USB host (the PC) so the device
-- (the DUT, USB_Top_Level) can be tested in simulation. It uses its own copy
-- of USB_TX to send packets and USB_RX to receive the DUT's replies.
--
-- Connect it to USB_Top_Level: the same usb_dp/usb_dm lines, and the DUT's
-- FIFO ports. The test sequence (test_process) is:
--
--   1. SET_ADDRESS(1)          : control OUT transfer, no data stage
--   2. GET_DESCRIPTOR(device)  : control IN transfer, 18 bytes in 3 packets
--                                (8 + 8 + 2), stored in DeviceDescriptor
--   3. EP1 OUT                 : send 4 bytes to the DUT; they appear in its RX FIFO
--   4. EP1 IN                  : poll; the TX FIFO is empty, so the DUT sends a ZLP
--   5. Read the DUT's RX FIFO  : expect x"78", x"56", x"34", x"12"
--   6. Write 4 bytes into the DUT's TX FIFO
--   7. EP1 IN                  : the DUT returns them; stored in DataReadFromDUT
--
-- The results are not checked automatically: look at DeviceDescriptor,
-- DataReadFromDUT and rx_fifo_rd_data in the wave window.
--
-- Simplifications (the DUT does not check either of these):
--   * Tokens are sent without their 5-bit CRC.
--   * Every packet waits for the previous one to finish; there are no SOFs.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.PKG_USB.all;

entity TestBenchDriver is
port
(
    rst             : in std_logic;
    clk_48MHz       : in std_logic;

    -- Tx FIFO interface (to the DUT)
    tx_fifo_wr_en   : out std_logic;
    tx_fifo_full    : in std_logic;
    tx_fifo_wr_data : out std_logic_vector(7 downto 0);

    -- Rx FIFO interface (to the DUT)
    rx_fifo_rd_en   : out std_logic;
    rx_fifo_empty   : in std_logic;
    rx_fifo_rd_data : in std_logic_vector(7 downto 0);

    -- USB interface
    usb_dp          : inout std_logic;
    usb_dm          : inout std_logic
);
end entity;

architecture rtl of TestBenchDriver is

    type slv_array_t is array (natural range <>) of std_logic_vector;

    constant USB_RX_BUFFER_BYTES : integer := USB_BUFFER_SIZE + 2; -- SYNC + PID + 8 data bytes
    constant USB_TX_BUFFER_BYTES : integer := USB_BUFFER_SIZE + 1; -- PID + 8 data bytes

    signal rx_new_message_rdy           : std_logic;
    signal rx_bytes_in_message          : unsigned(6 downto 0);
    signal rx_message                   : std_logic_vector(USB_RX_BUFFER_BYTES*8-1 downto 0);
    signal rx_message_data              : std_logic_vector(USB_RX_BUFFER_BYTES*8-1-16 downto 0);  -- rx_message without SYNC and PID

    signal tx_new_message_rdy           : std_logic;            -- Pulse: send tx_message
    signal tx_bits                      : integer := 0;         -- Bits to send: 8 (PID) + data bits
    signal tx_message                   : std_logic_vector(USB_TX_BUFFER_BYTES*8 - 1 downto 0);
    signal crc_bits                     : integer := 0;         -- CRC bits to append: 16 or 0
    signal tx_complete                  : std_logic;            -- Pulse: the packet has been sent

    signal DeviceDescriptor             : slv_array_t(0 to 17)(7 downto 0);  -- Device descriptor read from the DUT
    signal DataReadFromDUT              : slv_array_t(0 to 7)(7 downto 0);   -- EP1 IN data read from the DUT

begin

    rx_message_data <= rx_message(rx_message'left downto 16);

    -- The host's receiver: decodes the packets the DUT sends.
    TEST_USB_RX_INST : entity work.USB_RX
    generic map
    (
        USB_BUFFER_BYTES        => USB_RX_BUFFER_BYTES
    )
    port map
    (
        rst                     => rst,
        clk_48MHz               => clk_48MHz,
        usb_reset               => open,

        rx_new_message_rdy      => rx_new_message_rdy,
        rx_message              => rx_message,
        rx_bytes_in_message     => rx_bytes_in_message, -- SYNC + PID + data bytes + 2 CRC bytes
        rx_receving_packet      => open,

        usb_dp                  => usb_dp,
        usb_dm                  => usb_dm
    );


    -- The host's transmitter: sends packets to the DUT.
    TEST_USB_TX_INST : entity work.USB_TX
    generic map
    (
        TX_MSG_BYTES            => USB_TX_BUFFER_BYTES
    )
    port map
    (
        rst                     => rst,
        clk_48MHz               => clk_48MHz,

        tx_new_message_rdy      => tx_new_message_rdy,
        tx_bits                 => tx_bits,
        tx_message              => tx_message,
        crc_bits                => crc_bits,
        tx_complete             => tx_complete,

        usb_dp                  => usb_dp,
        usb_dm                  => usb_dm
    );


    test_process:process

        -- Send a token packet: PID, 7-bit address, 4-bit endpoint (USB 2.0 8.4.1).
        -- The token CRC5 is left out.
        procedure SendTokenPacket
        (
            constant PID                : in std_logic_vector(7 downto 0);
            constant DeviceAddress      : in std_logic_vector(7 downto 0);
            constant EndPointAddress    : in std_logic_vector(3 downto 0)
        )
        is
        begin

            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '1';
            tx_message(7 downto 0) <= PID;
            tx_message(14 downto 8) <= DeviceAddress(6 downto 0);
            tx_message(18 downto 15) <= EndPointAddress;
            tx_bits <= 19;      -- 8-bit PID + 7-bit address + 4-bit endpoint
            crc_bits <= 0;
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '0';
            wait until rising_edge(tx_complete);

        end procedure;

        -- Send the 8-byte DATA0 packet that follows a SETUP token (USB 2.0 9.3).
        procedure SendSetupRequestDataPacket
        (
            constant bmRequest      : in std_logic_vector(7 downto 0);
            constant bRequest       : in std_logic_vector(7 downto 0);
            constant wValue         : in std_logic_vector(15 downto 0);
            constant wIndex         : in std_logic_vector(15 downto 0);
            constant wLength        : in std_logic_vector(15 downto 0)
        )
        is
        begin
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '1';
            tx_message(7 downto 0) <= PID_TOKEN_DATA0;
            tx_message(15 downto 8) <= bmRequest;
            tx_message(23 downto 16) <= bRequest;
            tx_message(39 downto 24) <= wValue;
            tx_message(55 downto 40) <= wIndex;
            tx_message(71 downto 56) <= wLength;
            tx_bits <= 72;      -- PID + 8 bytes
            crc_bits <= 16;
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '0';
            wait until rising_edge(tx_complete);
        end procedure;


        -- Send a DATA0 packet. Data'low is the first bit sent, so for x"12345678"
        -- the bytes go out as 78, 56, 34, 12.
        procedure SendDataOutPacket
        (
            constant Data      : in std_logic_vector
        )
        is
        begin
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '1';
            tx_message(7 downto 0) <= PID_TOKEN_DATA0;
            tx_message(7+Data'Length downto 8) <= Data;
            tx_bits <= 8 + Data'Length;
            crc_bits <= 16;
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '0';
            wait until rising_edge(tx_complete);
        end procedure;

        -- Send a zero-length data packet (PID and CRC only). Used for the
        -- status stage of a control IN transfer, which is always DATA1.
        procedure SendZeroLengthPacket
        (
            constant PID       : in std_logic_vector(7 downto 0)
        )
        is
        begin
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '1';
            tx_message(7 downto 0) <= PID;
            tx_bits <= 8;
            crc_bits <= 16;
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '0';
            wait until rising_edge(tx_complete);
        end procedure;

        -- Send an ACK handshake.
        procedure SendACK
        is
        begin
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '1';
            tx_message(7 downto 0) <= PID_TOKEN_HANDSHAKE_ACK;
            tx_bits <= 8;
            crc_bits <= 0;
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '0';
            wait until rising_edge(tx_complete);
        end procedure;


        -- Copy the data bytes of the packet just received into ByteArray,
        -- starting at StartIndex.
        procedure StoreRxMessageIntoByteArray
        (
            signal   ByteArray  : inout slv_array_t;
            constant StartIndex : in integer
        )
        is
            variable BytesToStore   : integer:=0;
        begin
            wait until rising_edge(clk_48MHz);
            BytesToStore := to_integer(rx_bytes_in_message) - 4;   -- Leave out SYNC, PID and the 2 CRC bytes
            for i in 0 to BytesToStore-1 loop
                ByteArray(i+StartIndex) <= rx_message_data(7+8*i downto 8*i);
            end loop;
        end procedure;

        -- Write one byte into the DUT's TX FIFO.
        procedure WriteToTxFIFO
        (
            constant Data      : in std_logic_vector(7 downto 0)
        )
        is
        begin
            -- Wait until the FIFO has room.
            while tx_fifo_full = '1' loop
                wait for 1 us;
            end loop;
            wait until rising_edge(clk_48MHz);
            tx_fifo_wr_en <= '1';
            tx_fifo_wr_data <= Data;
            wait until rising_edge(clk_48MHz);
            tx_fifo_wr_en <= '0';
            wait until rising_edge(clk_48MHz);
        end procedure;

        -- Read every byte in the DUT's RX FIFO. Watch rx_fifo_rd_data in the waves.
        procedure ReadDataFromRXFIFO
        is
        begin
            while rx_fifo_empty = '0' loop
                wait until rising_edge(clk_48MHz);
                rx_fifo_rd_en <= '1';
                wait until rising_edge(clk_48MHz);
                rx_fifo_rd_en <= '0';
                wait until rising_edge(clk_48MHz);
            end loop;
        end procedure;

    begin

        rx_fifo_rd_en <= '0';

        tx_new_message_rdy <= '0';
        tx_fifo_wr_en <= '0';
        tx_fifo_wr_data <= (others => '0');
        tx_message <= (others => '0');
        tx_bits <= 0;
        crc_bits <= 0;

        -- Weak pull-up on D+ and pull-down on D-: the bus idles in J, as with a
        -- full-speed device attached.
        usb_dp <= 'H';
        usb_dm <= 'L';

        wait until rst = '0';
        wait for 2 us;

        -------------------------------------------------------------
        -- 1. SET_ADDRESS(1): control OUT transfer, no data stage --
        -------------------------------------------------------------
        -- Setup stage: SETUP token to address 0, EP0
        SendTokenPacket(PID_TOKEN_SETUP, x"00", x"0");
        -- bmRequestType = 0x00 (host to device), bRequest = SET_ADDRESS, wValue = 1
        SendSetupRequestDataPacket(x"00", USB_bRQST_SET_ADDRESS, x"0001", x"0000", x"0000");
        -- Wait for the DUT's ACK
        wait until rising_edge(rx_new_message_rdy);
        -- Status stage: IN token, still to address 0
        SendTokenPacket(PID_TOKEN_IN, x"00", x"0");
        -- Wait for the DUT's zero-length DATA1 packet
        wait until rising_edge(rx_new_message_rdy);
        -- ACK it. The DUT now answers to address 1.
        SendACK;

        ----------------------------------------------------------------
        -- 2. GET_DESCRIPTOR(device): control IN transfer, 18 bytes   --
        ----------------------------------------------------------------
        -- Setup stage: SETUP token to address 1, EP0
        SendTokenPacket(PID_TOKEN_SETUP, x"01", x"0");
        -- bmRequestType = 0x80 (device to host), bRequest = GET_DESCRIPTOR,
        -- wValue = device descriptor, index 0, wLength = 18
        SendSetupRequestDataPacket(x"80", USB_bRQST_GET_DESCRIPTOR, W_VAL_GET_DEVICE_DESCRIPTOR & x"00", x"0000", x"0012");
        -- Wait for the DUT's ACK
        wait until rising_edge(rx_new_message_rdy);

        -- Data stage, packet 1: bytes 0 to 7 (DATA1)
        SendTokenPacket(PID_TOKEN_IN, x"01", x"0");
        wait until rising_edge(rx_new_message_rdy);
        StoreRxMessageIntoByteArray(DeviceDescriptor, 0);
        SendACK;

        -- Data stage, packet 2: bytes 8 to 15 (DATA0)
        SendTokenPacket(PID_TOKEN_IN, x"01", x"0");
        wait until rising_edge(rx_new_message_rdy);
        StoreRxMessageIntoByteArray(DeviceDescriptor, 8);
        SendACK;

        -- Data stage, packet 3: bytes 16 and 17 (DATA1)
        SendTokenPacket(PID_TOKEN_IN, x"01", x"0");
        wait until rising_edge(rx_new_message_rdy);
        StoreRxMessageIntoByteArray(DeviceDescriptor, 16);
        SendACK;

        -- Status stage: OUT token and a zero-length DATA1 packet
        SendTokenPacket(PID_TOKEN_OUT, x"01", x"0");
        SendZeroLengthPacket(PID_TOKEN_DATA1);
        -- Wait for the DUT's ACK
        wait until rising_edge(rx_new_message_rdy);


        ---------------------------------------
        -- 3. EP1 OUT: host sends 4 bytes    --
        ---------------------------------------
        SendTokenPacket(PID_TOKEN_OUT, x"01", x"1");
        SendDataOutPacket(x"12345678");     -- Bytes go out as 78 56 34 12
        -- Wait for the DUT's ACK
        wait until rising_edge(rx_new_message_rdy);

        -------------------------------------------------------
        -- 4. EP1 IN: poll. The TX FIFO is empty, so the DUT --
        --    answers with a zero-length packet.             --
        -------------------------------------------------------
        SendTokenPacket(PID_TOKEN_IN, x"01", x"1");
        wait until rising_edge(rx_new_message_rdy);
        SendACK;

        --------------------------------------------------------------
        -- 5. Read the DUT's RX FIFO: expect 78, 56, 34, 12 in turn --
        --------------------------------------------------------------
        ReadDataFromRXFIFO;

        ----------------------------------------------
        -- 6. Write 4 bytes into the DUT's TX FIFO  --
        ----------------------------------------------
        WriteToTxFIFO(x"11");
        WriteToTxFIFO(x"22");
        WriteToTxFIFO(x"33");
        WriteToTxFIFO(x"44");

        --------------------------------------------------------
        -- 7. EP1 IN: the DUT sends the 4 bytes back (DATA1,  --
        --    because the ZLP in step 4 used DATA0)            --
        --------------------------------------------------------
        SendTokenPacket(PID_TOKEN_IN, x"01", x"1");
        wait until rising_edge(rx_new_message_rdy);
        StoreRxMessageIntoByteArray(DataReadFromDUT, 0);
        SendACK;


    wait;
    end process;

end rtl;
