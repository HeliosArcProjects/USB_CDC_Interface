library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;
use work.PKG_USB.all;

entity TestBenchDriver is
port
(
    rst             : in std_logic;
    clk_48MHz       : in std_logic;
    
    -- Tx FIFO interface
    tx_fifo_wr_en   : out std_logic;
    tx_fifo_full    : in std_logic;
    tx_fifo_wr_data : out std_logic_vector(7 downto 0);
    
    -- Rx FIFO interface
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

    constant USB_RX_BUFFER_BYTES : integer := USB_BUFFER_SIZE + 2; -- We need to add 2 because this includes the message data as well as the PID + Sync Byte.
    constant USB_TX_BUFFER_BYTES : integer := USB_BUFFER_SIZE + 1; -- We need to add 1 because this includes the message data and the Sync Byte.

    signal rx_new_message_rdy           : std_logic;
    signal rx_bytes_in_message          : unsigned(6 downto 0);
    signal rx_message                   : std_logic_vector(USB_RX_BUFFER_BYTES*8-1 downto 0);
    signal rx_message_data              : std_logic_vector(USB_RX_BUFFER_BYTES*8-1-16 downto 0);
    
    signal tx_new_message_rdy           : std_logic; -- control signal that indicates a new message is ready to be transmitted.
    signal tx_bits                      : integer;   -- is the number of tx bits to transmitted, includes the message bits + 8 bits in the PID field
    signal tx_message                   : std_logic_vector(USB_TX_BUFFER_BYTES*8 - 1 downto 0);
    signal crc_bits                     : integer; -- this is the number of CRC bits to add to the message. either 0 or 16.
    signal tx_complete                  : std_logic; -- This is asserted (goes high) when the USB transmitter has completed an operation.
    
    signal DeviceDescriptor             : slv_array_t(0 to 17)(7 downto 0);
    signal DataReadFromDUT              : slv_array_t(0 to 7)(7 downto 0);

begin

    rx_message_data <= rx_message(rx_message'left downto 16);

    -- This is the Recevier in the HOST which receives and interprets USB packets from our DUT
    -- so that we can inspect what was transmitted by the DUT.
    TEST_USB_RX_INST : entity USB_RX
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
        rx_bytes_in_message     => rx_bytes_in_message, -- This includes the number of data bytes + the 2 crc bytes + the PID + Sync Byte
        rx_receving_packet      => open,
        
        usb_dp                  => usb_dp,
        usb_dm                  => usb_dm
    );

    
    -- This is the transmitter in the HOST which transmits USB packets to our DUT.
    TEST_USB_TX_INST : entity USB_TX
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
        
        -- Sends Tokens To the DUT, More information can be found on page 199 of the USB_20.pdf.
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
            tx_bits <= 19;
            crc_bits <= 0;
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '0';
            wait until rising_edge(tx_complete);
            
        end procedure;
        
        -- Sends setup request data packet to the DUT, more information found on page 248 of the USB_20.pdf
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
            tx_bits <= 72;
            crc_bits <= 16;
            wait until rising_edge(clk_48MHz);
            tx_new_message_rdy <= '0';
            wait until rising_edge(tx_complete);
        end procedure;
        
        
        -- Sends a data out packet to the DUT, more information found on page 206 of the USB_20.pdf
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
        
        -- Sends an ACK packet to the DUT, more information found on page 206 of the USB_20.pdf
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
        
        
        -- Stores bytes in the rx_message into an array that we specify
        procedure StoreRxMessageIntoByteArray
        (
            signal   ByteArray  : inout slv_array_t;
            constant StartIndex : in integer
        )
        is
            variable BytesToStore   : integer:=0;
        begin
            wait until rising_edge(clk_48MHz);
            BytesToStore := to_integer(rx_bytes_in_message) - 4;
            for i in 0 to BytesToStore-1 loop
                ByteArray(i+StartIndex) <= rx_message_data(7+8*i downto 8*i);
            end loop;
        end procedure;

        -- This procedure can be used to write a single byte of data into the DUT's TxFIFO
        procedure WriteToTxFIFO
        (
            constant Data      : in std_logic_vector(7 downto 0)
        )
        is 
        begin
            -- Wait until a slot in our FIFO buffer frees up.
            while tx_fifo_full = '1' loop
                wait for 1us;
            end loop;
            wait until rising_edge(clk_48MHz);
            tx_fifo_wr_en <= '1';
            tx_fifo_wr_data <= Data;
            wait until rising_edge(clk_48MHz);
            tx_fifo_wr_en <= '0';
            wait until rising_edge(clk_48MHz);
        end procedure;
        
        -- This procedure can be used to read all data bytes stored in the DUT's RxFIFO
        procedure ReadDataFromRXFIFO
        is 
        begin
            -- We check if the receive FIFO is NOT empty
            -- As long as it is NOT empty, then we keep reading bytes from the Rx FIFO.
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
        
        usb_dp <= 'H';
        usb_dm <= 'L';
        
        wait until rst = '0';
        wait for 2us;
        
        -------------------------------
        -- Assign USB Device Address --
        -------------------------------
        -- Send a Setup Token 
        SendTokenPacket(PID_TOKEN_SETUP, x"00", x"0");
        -- Setup Request Data packet (Control Out Transfer)
        SendSetupRequestDataPacket(x"00", USB_bRQST_SET_ADDRESS, x"0001", x"0000", x"0000");
        -- Wait for ACK from DUT
        wait until rising_edge(rx_new_message_rdy);
        -- Send an IN Token to terminate the Control out transfer
        SendTokenPacket(PID_TOKEN_IN, x"00", x"0");
        -- Wait for the DUT to send us a ZLP
        wait until rising_edge(rx_new_message_rdy);
        -- Send an ACK to the DUT
        SendACK;
        
        ---------------------------
        -- Get Device Descriptor --
        ---------------------------
        -- Send a Setup Token 
        SendTokenPacket(PID_TOKEN_SETUP, x"01", x"0");
        -- Setup Request Data packet (Control Out Transfer)
        SendSetupRequestDataPacket(x"80", USB_bRQST_GET_DESCRIPTOR, W_VAL_GET_DEVICE_DESCRIPTOR & x"00", x"0000", x"0012");
        -- Wait for ACK from DUT
        wait until rising_edge(rx_new_message_rdy);
        
        -- Send an IN token to read the first 8 bytes of the Device Descriptor
        SendTokenPacket(PID_TOKEN_IN, x"01", x"0");
        -- Wait for the DUT to respond with the first 8 bytes of Device Descriptor data
        wait until rising_edge(rx_new_message_rdy);
        -- Store the first 8 device descriptor bytes from DeviceDescriptor(0) to DeviceDescriptor(7)
        StoreRxMessageIntoByteArray(DeviceDescriptor, 0);
        -- Send an ACK to the DUT
        SendACK;
        
        -- Send an IN token to read the second 8 bytes of the Device Descriptor
        SendTokenPacket(PID_TOKEN_IN, x"01", x"0");
        -- Wait for the DUT to respond with the second 8 bytes of Device Descriptor data
        wait until rising_edge(rx_new_message_rdy);
        -- Store the second 8 device descriptor bytes from DeviceDescriptor(8) to DeviceDescriptor(15)
        StoreRxMessageIntoByteArray(DeviceDescriptor, 8);
        -- Send an ACK to the DUT
        SendACK;
        
        -- Send an IN token to read the last 2 bytes of the Device Descriptor
        SendTokenPacket(PID_TOKEN_IN, x"01", x"0");
        -- Wait for the DUT to respond with the last 2 bytes of Device Descriptor data
        wait until rising_edge(rx_new_message_rdy);
        -- Store the last 2 device descriptor bytes from DeviceDescriptor(16) to DeviceDescriptor(17)
        StoreRxMessageIntoByteArray(DeviceDescriptor, 16);
        -- Send an ACK to the DUT
        SendACK;
        
        -- Now Send an OUT token to start terminating the Control IN transfer
        SendTokenPacket(PID_TOKEN_OUT, x"01", x"0");
        -- Send a DATA packet to the DUT to terminate the transfer
        SendDataOutPacket(x"00");
        -- Wait for the DUT to ACK 
        wait until rising_edge(rx_new_message_rdy);
        
        
        --------------------------------
        -- Host Writes Data To Device --
        --------------------------------
        -- Send OUT token to Endpoint 1 to start a data transfer from Host to Device.
        SendTokenPacket(PID_TOKEN_OUT, x"01", x"1");
        -- Send 4 byte of data to the DUT
        SendDataOutPacket(x"12345678");
        -- Wait for ACK from DUT
        wait until rising_edge(rx_new_message_rdy);
        -- Send an IN token to terminate the OUT Transfer
        SendTokenPacket(PID_TOKEN_IN, x"01", x"1");
        -- Wait for a Zero Length Packet from the DUT
        wait until rising_edge(rx_new_message_rdy);
        -- Send ACK to DUT (for receving the ZLP)
        SendACK;
        
        --------------------------------------
        -- Read the Receive FIFO in the DUT --
        --------------------------------------
        -- Now we check if we have received all 4 bytes from the Host into our receive FIFO.
        -- We should see 0x78, 0x56, 0x34 and 0x12 in that order read out from the RX FIFO.
        ReadDataFromRXFIFO;
        
        ---------------------------------------------------------
        -- Now We Write 4 Data bytes to the Tx FIFO of the DUT --
        ---------------------------------------------------------
        -- This allows us to transmit data from the DUT to the HOST
        WriteToTxFIFO(x"11");
        WriteToTxFIFO(x"22");
        WriteToTxFIFO(x"33");
        WriteToTxFIFO(x"44");
        
        -----------------------------
        -- Host Polls DUT for data --
        -----------------------------
        -- Send IN token to Endpoint 1 to start a data transfer from the DUT to the Host
        SendTokenPacket(PID_TOKEN_IN, x"01", x"1");
        -- Wait for the DUT to respond with data in it's Tx FIFO
        wait until rising_edge(rx_new_message_rdy);
        -- Now that the data from the DUT is available in rx_message, we store this in DataReadFromDUT
        StoreRxMessageIntoByteArray(DataReadFromDUT, 0);
        -- Terminate the transfer by sending an ACK to the DUT
        SendACK;
        
        
    wait;
    end process;

end rtl;