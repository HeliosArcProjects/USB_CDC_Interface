--------------------------------------------------------------------------------
-- USB_Top_Level
--
-- A full-speed (12 Mbit/s) USB device that appears to the PC as a virtual COM
-- port (USB CDC ACM class). Bytes the PC sends to the COM port come out of the
-- RX FIFO; bytes written to the TX FIFO arrive at the PC's COM port.
--
-- Block diagram
-- -------------
--
--   usb_dp/usb_dm --> USB_RX --> FilterRxMessage --> USB_State_Machine --> USB_TX --> usb_dp/usb_dm
--                                                      |        |      |
--                                          Descriptor_ROM   RxFIFO   TxFIFO
--                                                             |        |
--                                                     rx_fifo_*      tx_fifo_*   (user logic)
--
-- Endpoints
-- ---------
--   EP0      : control. Enumeration (descriptors, address, configuration) and
--              the CDC requests (line coding, control line state).
--   EP1 OUT  : bulk, PC -> FPGA serial data. Stored in the RX FIFO.
--   EP1 IN   : bulk, FPGA -> PC serial data. Taken from the TX FIFO.
--   EP2 IN   : interrupt. SERIAL_STATE notifications (UART overrun, parity
--              and framing errors).
--
-- How a USB transaction works
-- ---------------------------
-- The host starts everything. Each transaction is:
--   token (SETUP / IN / OUT)  ->  data packet (DATA0 / DATA1)  ->  handshake (ACK / NAK / STALL)
-- For OUT and SETUP the host sends the data and we answer with the handshake.
-- For IN we send the data (or NAK/STALL) and the host answers with ACK.
--
-- A control transfer on EP0 has three stages:
--   Setup  : SETUP token + 8-byte DATA0 packet holding the request.
--   Data   : optional. IN transactions (control IN, e.g. GET_DESCRIPTOR) or
--            OUT transactions (control OUT, e.g. SET_LINE_CODING).
--   Status : one transaction in the opposite direction with a zero-length
--            data packet (ZLP), which confirms the transfer.
--
-- Data toggle
-- -----------
-- Data packets alternate DATA0, DATA1, DATA0, ... per endpoint, and only move
-- on when the packet has been ACKed. If an ACK is lost, the same PID is sent
-- again, so the receiver can spot and drop the repeat. See PID_Toggle.
--
-- Receive path
-- ------------
--  * USB_RX also hears our own transmissions. TxBlanking ignores everything
--    from the start of our packet until 32 clocks after it ends.
--  * FilterRxMessage drops SOF packets, turns an ACK from the host into a
--    one-clock rx_ack pulse, and passes tokens and data packets on as
--    process_new_rx_msg, but only if the last token was addressed to us.
--  * rx_token_event = process_new_rx_msg or replay_token. A replay re-delivers
--    a token that arrived while we were waiting for an ACK (see
--    SM_WAIT_FOR_ACK_FROM_HOST).
--
-- Needs VHDL-2008: SM_GET_LINE_CODING reads the UART setting output ports,
-- and USB_TX uses expressions in a port map.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.PKG_USB.all;

entity USB_Top_Level is
port
(
    nrst                : in std_logic;     -- Asynchronous reset, active low
    clk_48MHz           : in std_logic;     -- 48 MHz clock from a PLL outside this module

    -- TX data interface: bytes from the user logic to the PC
    tx_fifo_wr_en       : in std_logic;     -- Pulse to write tx_fifo_wr_data
    tx_fifo_full        : out std_logic;    -- Do not write while '1'
    tx_fifo_wr_data     : in std_logic_vector(7 downto 0);

    -- RX data interface: bytes from the PC to the user logic
    rx_fifo_rd_en       : in std_logic;     -- Pulse to remove the byte on rx_fifo_rd_data
    rx_fifo_empty       : out std_logic;    -- '1' when there is nothing to read
    rx_fifo_rd_data     : out std_logic_vector(7 downto 0); -- Oldest byte (show-ahead, see fifo_simple)

    -- UART settings chosen by the PC (SET_LINE_CODING), PSTN 1.2 Table 17
    UARTBaudRate        : out std_logic_vector(31 downto 0); -- dwDTERate   : baud rate in bits per second
    UARTDataBits        : out std_logic_vector(7 downto 0);  -- bDataBits   : 5, 6, 7, 8 or 16
    UARTStopBits        : out std_logic_vector(7 downto 0);  -- bCharFormat : 0 = 1 stop bit, 1 = 1.5, 2 = 2
    UARTParity          : out std_logic_vector(7 downto 0);  -- bParityType : 0 none, 1 odd, 2 even, 3 mark, 4 space

    -- UART control lines set by the PC (SET_CONTROL_LINE_STATE)
    rts                 : out std_logic;
    dtr                 : out std_logic;

    -- UART error inputs. A one-clock pulse is enough: each error is latched
    -- until it has been reported to the PC in a SERIAL_STATE notification.
    bOverrun            : in std_logic;
    bParity             : in std_logic;
    bFraming            : in std_logic;

    -- USB data lines
    usb_dp              : inout std_logic;
    usb_dm              : inout std_logic
);
end entity;

architecture rtl of USB_Top_Level is

    function max_int(a, b : integer) return integer is
    begin
        if a > b then
            return a;
        else
            return b;
        end if;
    end function;

    constant SERIAL_STATE_BYTES     : integer := 10; -- CDC SERIAL_STATE notification: 8-byte header + 2-byte bitmap
    -- tx_message holds the PID plus the largest data field we ever send.
    constant USB_TX_BUFFER_BYTES    : integer := max_int(SERIAL_STATE_BYTES, USB_BUFFER_SIZE) + 1; -- + 1 for the PID byte
    -- rx_message holds SYNC + PID + the largest data field. The 2 CRC bytes of a
    -- full packet do not fit and are dropped (the CRC is not checked).
    constant USB_RX_BUFFER_BYTES    : integer := USB_BUFFER_SIZE + 2;

    type SMState_type Is
    (
        SM_IDLE,                                -- Wait for a token
        SM_DECODE_PID,                          -- Token received outside a control transfer: what is it?
        SM_WAIT_FOR_SETUP_REQUEST_DATA_PACKET,  -- SETUP received: wait for its 8-byte DATA0 packet
        SM_PROCESS_SETUP_REQUEST,               -- Decode the request
        SM_SET_CONTROL_LINE_STATE,              -- Act on SET_CONTROL_LINE_STATE (RTS, DTR)
        SM_SET_CONFIGURATION,                   -- Act on SET_CONFIGURATION
        SM_SET_ADDRESS,                         -- Act on SET_ADDRESS
        SM_SET_LINE_CODING,                     -- Store the SET_LINE_CODING data packet
        SM_WAIT_CONTROL_TRANSFER,               -- Inside a control transfer: wait for the next token
        SM_END_CONTROL_TRANSFER,                -- Status stage
        SM_RESPOND_TO_CONTROL_OUT_TOKEN,        -- Control OUT data stage: wait for the host's data packet
        SM_RESPOND_TO_CONTROL_IN_TOKEN,         -- Control IN data stage: which reply do we send?
        SM_SEND_ACK,                            -- Send ACK
        SM_SEND_NACK,                           -- Send NAK
        SM_NAK_AFTER_DATA,                      -- Wait for the host's data packet, then NAK it
        SM_SEND_STALL,                          -- Send STALL
        SM_STALL_AFTER_DATA,                    -- Wait for the host's data packet, then STALL it
        SM_WAIT_FOR_TX_COMPLETE,                -- Wait for a handshake to finish sending
        SM_SEND_ZERO_LENGTH_PACKET,             -- Send a ZLP on EP0
        SM_GET_DESCRIPTOR,                      -- Start the next GET_DESCRIPTOR packet
        SM_GET_THE_DESCRIPTOR,                  -- Copy up to 8 descriptor bytes from the ROM into tx_message
        SM_GET_LINE_CODING,                     -- Reply to GET_LINE_CODING
        SM_GET_CONFIGURATION,                   -- Reply to GET_CONFIGURATION
        SM_GET_INTERFACE,                       -- Reply to GET_INTERFACE
        SM_GET_STATUS,                          -- Reply to GET_STATUS
        SM_SEND_SERIAL_STATUS,                  -- EP2 IN: SERIAL_STATE notification, or NAK
        SM_SEND_DATA_TO_HOST,                   -- EP1 IN: a packet from the TX FIFO, or a ZLP
        SM_GET_DATA_FROM_HOST,                  -- EP1 OUT: wait for the data packet and store it
        SM_WAIT_FOR_ACK_FROM_HOST,              -- We sent a data packet: wait for the host's ACK
        SM_ERROR                                -- Unsupported request: STALL
    );

    signal fpga_rst                 : std_logic;    -- Active-high reset for the whole USB device
    signal usb_reset                : std_logic;    -- USB bus reset detected by USB_RX

    signal rst_counter              : unsigned(3 downto 0);
    signal rx_new_message_rdy       : std_logic;
    signal rx_message               : std_logic_vector(USB_RX_BUFFER_BYTES*8-1 downto 0); -- Received packet, SYNC in bits 7..0
    signal rx_bytes_in_message      : unsigned(6 downto 0); -- Bytes received, SYNC, PID and CRC included


    signal tx_new_message_rdy       : std_logic;            -- Pulse: send tx_message
    signal tx_bits                  : integer := 0;         -- Bits to send: 8 (PID) + data bits
    signal tx_message               : std_logic_vector(USB_TX_BUFFER_BYTES*8 - 1 downto 0);  -- PID in bits 7..0, data above
    signal crc_bits                 : integer := 0;         -- CRC bits to append: 16 for data packets, 0 for handshakes
    signal tx_complete              : std_logic;            -- Pulse: USB_TX has finished sending



    signal SMState                  : SMState_type;
    signal SMNextState              : SMState_type;         -- Where to go after a handshake or an ACKed data packet

    ---------------------------------------
    -- Transmitter/Receiver Status Flags --
    ---------------------------------------
    signal transmitting_msg         : std_logic;    -- '1' while our own packet (and its echo) is on the bus
    signal rx_msg_valid             : std_logic;    -- A token or data packet was received (not our own echo)
    signal rx_msg_valid_dly         : std_logic;
    signal process_new_rx_msg       : std_logic;    -- Pulse: a token or data packet for us is ready to process

    ----------------------------------------------------------
    -- Data PID (DATA0 or DATA1) for the next packet we send --
    ----------------------------------------------------------
    signal DATA_PID_EP0             : std_logic_vector(7 downto 0);
    signal DATA_PID_EP1             : std_logic_vector(7 downto 0);
    signal DATA_PID_EP2             : std_logic_vector(7 downto 0);

    ------------------------------
    -- Fields of the last token --
    ------------------------------
    signal TOKEN_PID                : std_logic_vector(7 downto 0);    -- PID of the last token or data packet
    signal PRE_TOKEN_PID            : std_logic_vector(7 downto 0);    -- PID straight out of rx_message
    signal TOKEN_ADDRESS            : std_logic_vector(6 downto 0);    -- Device address of the last token
    signal MY_USB_ADDRESS           : std_logic_vector(6 downto 0);    -- Our address (0 until SET_ADDRESS completes)
    signal MY_LATCHED_USB_ADDRESS   : std_logic_vector(6 downto 0);    -- New address from SET_ADDRESS, applied after the status stage
    signal TOKEN_ENDP               : std_logic_vector(3 downto 0);    -- Endpoint of the last token


    ---------------------------------------------------------
    -- Fields of the setup request (USB 2.0 Table 9-2)    --
    ---------------------------------------------------------
    signal Setup_Data_Packet_bmRequestType  : std_logic_vector(7 downto 0);
    signal Setup_Data_Packet_bRequest       : std_logic_vector(7 downto 0);
    signal Setup_Data_Packet_wValue         : std_logic_vector(15 downto 0);
    signal Setup_Data_Packet_wIndex         : std_logic_vector(15 downto 0);
    signal Setup_Data_Packet_wLength        : std_logic_vector(15 downto 0);   -- Most bytes the host wants back
    signal Setup_Direction                  : std_logic;                       -- DIR_OUT or DIR_IN

    ------------------------------------------------
    -- wValue as used by GET_DESCRIPTOR (USB 9.4.3) --
    ------------------------------------------------
    signal Descriptor_Type_Requested        : std_logic_vector(7 downto 0);
    signal Descriptor_Index_Requested       : std_logic_vector(7 downto 0);

    --------------------
    -- Descriptor ROM --
    --------------------
    signal descriptor_addr                  : unsigned(7 downto 0);
    signal descriptor_data                  : std_logic_vector(7 downto 0);   -- ROM byte at descriptor_addr, one clock later

    -------------------------
    -- Descriptor Counters --
    -------------------------
    -- descriptor_bytes_sent is the 1-based number of the next descriptor byte.
    -- It starts at 1, so "descriptor_bytes_sent > descriptor_size" means every
    -- byte has been sent.
    signal descriptor_bytes_sent                    : unsigned(11 downto 0);
    signal descriptor_bytes_collected_this_packet   : integer range 0 to 15;
    signal descriptor_size                          : unsigned(11 downto 0);   -- Length of the requested descriptor

    ------------------
    -- FIFO Signals --
    ------------------
    signal rx_bytes_from_host                       : unsigned(6 downto 0);   -- Data bytes in rx_message (no SYNC, PID or CRC)
    signal rx_fifo_wen                              : std_logic;
    signal tx_fifo_rd_en                            : std_logic;
    signal tx_fifo_empty                            : std_logic;
    signal tx_fifo_rd_data                          : std_logic_vector(USB_BUFFER_SIZE*8-1 downto 0);
    signal tx_fifo_bits                             : unsigned(9 downto 0);   -- Data bits in tx_fifo_rd_data

    --------------------------------
    -- Host Handshaking Responses --
    --------------------------------
    signal rx_ack                           : std_logic;    -- Pulse: the host sent ACK

    -------------------
    -- Other Signals --
    -------------------
    signal bConfigurationValue              : std_logic_vector(7 downto 0);   -- Set by SET_CONFIGURATION, read by GET_CONFIGURATION


    signal ack_received        : std_logic;  -- 1-cycle pulse: host ACKed our data packet
    signal replay_token        : std_logic;  -- 1-cycle pulse: re-deliver a token that arrived while waiting for ACK
    signal rx_token_event      : std_logic;  -- Pulse: a token or data packet to act on (new or replayed)
    signal pop_tx_fifo_on_ack  : std_logic;  -- The packet in flight came from the TX FIFO
    signal pkt_desc_addr       : unsigned(7 downto 0);   -- Descriptor position at the start of this packet
    signal pkt_desc_sent       : unsigned(11 downto 0);

    signal ep0_stall            : std_logic;  -- Current control request is unsupported: STALL its next EP0 transaction
    signal desc_pkt_in_flight   : std_logic;  -- The packet awaiting ACK is a descriptor packet

    signal rx_fifo_ready        : std_logic;  -- RX FIFO has room for a full packet

    signal serial_errors_pending   : std_logic_vector(2 downto 0); -- (2) overrun, (1) parity, (0) framing, latched until reported
    signal serial_errors_sent      : std_logic_vector(2 downto 0); -- The bits carried by the notification awaiting ACK
    signal serial_pkt_in_flight    : std_logic;                    -- The packet awaiting ACK is a SERIAL_STATE notification

    signal tx_ending                : std_logic;            -- tx_complete seen, counting down the guard time
    signal tx_holdoff               : unsigned(4 downto 0); -- Guard time after tx_complete (32 clocks)

    signal DATA_PID_EP1_OUT         : std_logic_vector(7 downto 0); -- Expected PID of the next EP1 OUT data packet
    signal ep1_out_accepted         : std_logic;                    -- 1-cycle pulse: a new EP1 OUT packet was stored

begin

    ----------------------------------------------------------------------------
    -- Reset
    -- fpga_rst is high while rst_counter counts from 0 to 8, i.e. for 8 clocks
    -- after nrst is released or after a USB bus reset ends. A USB bus reset
    -- therefore puts the whole device back to its power-up state (address 0,
    -- unconfigured, default line coding, empty FIFOs).
    ----------------------------------------------------------------------------
    fpga_rst <= not(rst_counter(rst_counter'left));

    ResetGen:process(nrst, clk_48MHz)
    begin
        if nrst = '0' then
            rst_counter <= (others => '0');
        elsif rising_edge(clk_48MHz) then
            if usb_reset = '1' then
                rst_counter <= (others => '0');
            elsif rst_counter(rst_counter'left) = '0' then
                rst_counter <= rst_counter + 1;
            end if;
        end if;
    end process;

    ----------------------------------------------------------------------------
    -- USB receiver, transmitter and descriptor ROM
    ----------------------------------------------------------------------------
    USB_RX_INST : entity work.USB_RX
    generic map
    (
        USB_BUFFER_BYTES        => USB_RX_BUFFER_BYTES
    )
    port map
    (
        rst                     => fpga_rst,
        clk_48MHz               => clk_48MHz,
        usb_reset               => usb_reset,

        rx_new_message_rdy      => rx_new_message_rdy,
        rx_message              => rx_message,
        rx_bytes_in_message     => rx_bytes_in_message,
        rx_receving_packet      => open,

        usb_dp                  => usb_dp,
        usb_dm                  => usb_dm
    );


    USB_TX_INST : entity work.USB_TX
    generic map
    (
        TX_MSG_BYTES           => USB_TX_BUFFER_BYTES
    )
    port map
    (
        rst                    => fpga_rst,
        clk_48MHz              => clk_48MHz,

        tx_new_message_rdy     => tx_new_message_rdy,
        tx_bits                => tx_bits,
        tx_message             => tx_message,
        crc_bits               => crc_bits,
        tx_complete            => tx_complete,

        usb_dp                 => usb_dp,
        usb_dm                 => usb_dm
    );

    Descriptor_ROM_Inst : entity work.Descriptor_ROM
    generic map(
        BUFFER_BYTES    => std_logic_vector(to_unsigned(USB_BUFFER_SIZE, 8))   -- wMaxPacketSize of EP1
    )
    port map(
        clk             => clk_48MHz,
        address         => std_logic_vector(descriptor_addr),
        data            => descriptor_data
    );


    PRE_TOKEN_PID <= rx_message(15 downto 8);

    ----------------------------------------------------------------------------
    -- Echo blanking
    -- Our receiver also hears everything our transmitter sends. Ignore all
    -- received packets from the start of a transmission until 32 clocks after
    -- tx_complete. Our own echo always completes within that window, and the
    -- host's next packet can never complete inside it.
    ----------------------------------------------------------------------------
    TxBlanking:process(fpga_rst, clk_48MHz)
    begin
        if fpga_rst = '1' then
            transmitting_msg <= '0';
            tx_ending        <= '0';
            tx_holdoff       <= (others => '0');
        elsif rising_edge(clk_48MHz) then
            if tx_new_message_rdy = '1' then
                transmitting_msg <= '1';
                tx_ending        <= '0';
            elsif tx_complete = '1' then
                tx_ending        <= '1';
                tx_holdoff       <= (others => '1');    -- 31 -> 32 clocks including the final one
            elsif tx_ending = '1' then
                if tx_holdoff = 0 then
                    transmitting_msg <= '0';
                    tx_ending        <= '0';
                else
                    tx_holdoff <= tx_holdoff - 1;
                end if;
            end if;
        end if;
    end process;

    ----------------------------------------------------------------------------
    -- Filter the received packets.
    --
    -- Clock 1 : rx_msg_valid = a token or data packet (not SOF, not a
    --           handshake, not our own echo). rx_ack = an ACK from the host.
    -- Clock 2 : capture TOKEN_PID, and for a token its address and endpoint.
    -- Clock 3 : process_new_rx_msg = rx_msg_valid, if TOKEN_ADDRESS is ours.
    --
    -- A data packet has no address field, so TOKEN_ADDRESS still holds the
    -- address of the token before it. A data packet is therefore only passed on
    -- when the token it follows was for us.
    ----------------------------------------------------------------------------
    FilterRxMessage:process(clk_48MHz)
    begin
        if rising_edge(clk_48MHz) then

            case PRE_TOKEN_PID is
                when PID_TOKEN_SOF              => rx_msg_valid <= '0'; -- Start of frame: nothing to do
                when PID_TOKEN_HANDSHAKE_ACK    => rx_msg_valid <= '0'; -- Handshakes are handled by rx_ack below
                when PID_TOKEN_HANDSHAKE_NACK   => rx_msg_valid <= '0'; -- A host never sends NAK
                when PID_TOKEN_STALL            => rx_msg_valid <= '0'; -- A host never sends STALL
                when others                     => rx_msg_valid <= rx_new_message_rdy and not(transmitting_msg);
            end case;

            case PRE_TOKEN_PID is
                when PID_TOKEN_HANDSHAKE_ACK    => rx_ack <= rx_new_message_rdy and not(transmitting_msg); -- The host ACKed our data packet
                when others                     => rx_ack <= '0';
            end case;

            if rx_msg_valid = '1' then
                TOKEN_PID <= PRE_TOKEN_PID;

                case PRE_TOKEN_PID is
                    when PID_TOKEN_IN | PID_TOKEN_OUT | PID_TOKEN_SETUP =>
                        TOKEN_ADDRESS <= rx_message(22 downto 16); -- 7-bit device address
                        TOKEN_ENDP <= rx_message(26 downto 23);    -- 4-bit endpoint number
                    when others =>
                        -- Data packets have no address or endpoint: keep the token's.
                end case;

            end if;

            -- Delay rx_msg_valid by one clock so it lines up with TOKEN_ADDRESS.
            rx_msg_valid_dly <= rx_msg_valid;

            -- Only pass on packets for our address.
            if TOKEN_ADDRESS = MY_USB_ADDRESS then
                process_new_rx_msg <= rx_msg_valid_dly;
            else
                process_new_rx_msg <= '0';
            end if;

        end if;
    end process;


    Setup_Direction <= Setup_Data_Packet_bmRequestType(7); -- 0 = Host To Device (Control Out Transfer), 1 = Device To Host (Control In Transfer)
    rx_token_event  <= process_new_rx_msg or replay_token;

    -- For GET_DESCRIPTOR, wValue is split in two (USB 2.0 9.4.3):
    Descriptor_Type_Requested <= Setup_Data_Packet_wValue(15 downto 8); -- Which descriptor (device, configuration, string, ...)
    Descriptor_Index_Requested <= Setup_Data_Packet_wValue(7 downto 0); -- Which one of them (only used for strings)

    ----------------------------------------------------------------------------
    -- Data toggle (DATA0 / DATA1) for each endpoint.
    -- The PID we send moves on only when the host ACKs our packet
    -- (ack_received). TOKEN_ENDP says which endpoint the ACK belongs to.
    ----------------------------------------------------------------------------
    PID_Toggle:process(fpga_rst, clk_48MHz)
    begin
        if fpga_rst = '1' then
            -- EP0 starts at DATA1. Bulk/interrupt endpoints (EP1, EP2) must start at DATA0 (USB 2.0 9.4.7).
            DATA_PID_EP0 <= PID_TOKEN_DATA1;
            DATA_PID_EP1 <= PID_TOKEN_DATA0;
            DATA_PID_EP2 <= PID_TOKEN_DATA0;
            DATA_PID_EP1_OUT <= PID_TOKEN_DATA0;
        elsif rising_edge(clk_48MHz) then

            -- EP1 IN and EP2 IN.
            -- SET_CONFIGURATION resets the EP1/EP2 data PIDs to DATA0 (USB 2.0 9.4.7).
            -- Otherwise, each time the host ACKs one of our packets, toggle that endpoint's PID.
            if SMState = SM_SET_CONFIGURATION then
                DATA_PID_EP1 <= PID_TOKEN_DATA0;
                DATA_PID_EP2 <= PID_TOKEN_DATA0;
            elsif ack_received = '1' then
                case TOKEN_ENDP is
                    when "0001" => if DATA_PID_EP1 = PID_TOKEN_DATA1 then DATA_PID_EP1 <= PID_TOKEN_DATA0; else DATA_PID_EP1 <= PID_TOKEN_DATA1; end if;
                    when "0010" => if DATA_PID_EP2 = PID_TOKEN_DATA1 then DATA_PID_EP2 <= PID_TOKEN_DATA0; else DATA_PID_EP2 <= PID_TOKEN_DATA1; end if;
                    when others =>
                end case;
            end if;

            -- EP1 OUT: the PID we expect from the host. It starts at DATA0 after
            -- SET_CONFIGURATION and flips each time we accept (store and ACK) a new packet.
            if SMState = SM_SET_CONFIGURATION then
                DATA_PID_EP1_OUT <= PID_TOKEN_DATA0;
            elsif ep1_out_accepted = '1' then
                if DATA_PID_EP1_OUT = PID_TOKEN_DATA1 then DATA_PID_EP1_OUT <= PID_TOKEN_DATA0; else DATA_PID_EP1_OUT <= PID_TOKEN_DATA1; end if;
            end if;

            -- EP0. Every control transfer starts with the setup stage (always DATA0),
            -- so our first data packet is always DATA1: reset to DATA1 on every SETUP.
            -- After that, toggle on each ACK, as for the other endpoints.
            if SMState = SM_WAIT_FOR_SETUP_REQUEST_DATA_PACKET then
                DATA_PID_EP0 <= PID_TOKEN_DATA1;
            elsif ack_received = '1' then
                case TOKEN_ENDP is
                    when "0000" => if DATA_PID_EP0 = PID_TOKEN_DATA1 then DATA_PID_EP0 <= PID_TOKEN_DATA0; else DATA_PID_EP0 <= PID_TOKEN_DATA1; end if;
                    when others =>
                end case;
            end if;

        end if;
    end process;

    ----------------------------------------------------------------------------
    -- Main state machine
    --
    -- Handshakes (ACK / NAK / STALL) go through SM_WAIT_FOR_TX_COMPLETE, and
    -- data packets go through SM_WAIT_FOR_ACK_FROM_HOST. Both then go to
    -- SMNextState. SM_IDLE sets SMNextState to SM_IDLE, and
    -- SM_WAIT_CONTROL_TRANSFER sets it to itself, so EP1/EP2 traffic that
    -- arrives in the middle of a control transfer returns to the control
    -- transfer afterwards.
    --
    -- Typical control OUT transfer with no data stage (SET_ADDRESS):
    --   SETUP  : IDLE -> DECODE_PID -> WAIT_FOR_SETUP_REQUEST_DATA_PACKET
    --   DATA0  : -> SEND_ACK -> WAIT_FOR_TX_COMPLETE -> PROCESS_SETUP_REQUEST -> SET_ADDRESS -> WAIT_CONTROL_TRANSFER
    --   IN     : -> END_CONTROL_TRANSFER -> SEND_ZERO_LENGTH_PACKET -> WAIT_FOR_ACK_FROM_HOST
    --   ACK    : -> IDLE (the new address takes effect here)
    --
    -- Typical control IN transfer (GET_DESCRIPTOR):
    --   SETUP, DATA0 : as above, PROCESS_SETUP_REQUEST -> WAIT_CONTROL_TRANSFER
    --   IN     : -> RESPOND_TO_CONTROL_IN_TOKEN -> GET_DESCRIPTOR -> GET_THE_DESCRIPTOR -> WAIT_FOR_ACK_FROM_HOST
    --   ACK    : -> WAIT_CONTROL_TRANSFER  (repeat IN/ACK until the descriptor is sent)
    --   OUT    : -> END_CONTROL_TRANSFER (status stage: wait for the host's ZLP)
    --   DATA1  : -> SEND_ACK -> WAIT_FOR_TX_COMPLETE -> IDLE
    ----------------------------------------------------------------------------
    USB_State_Machine:process(fpga_rst, clk_48MHz)
    begin
        if fpga_rst = '1' then
            SMState <= SM_IDLE;
            SMNextState <= SM_IDLE;

            rx_fifo_wen <= '0';

            tx_message <= (others => '0');
            tx_new_message_rdy <= '0';
            tx_bits <= 0;
            crc_bits <= 0;

            tx_fifo_rd_en <= '0';

            MY_USB_ADDRESS <= (others => '0');
            MY_LATCHED_USB_ADDRESS <= (others => '0');

            rts <= '0';
            dtr <= '0';

            descriptor_bytes_collected_this_packet <= 0;

            -- Default line coding until the host sends SET_LINE_CODING: 115200 baud, 8N1 (PSTN 1.2 Table 17).
            UARTBaudRate <= x"0001C200";   -- dwDTERate   = 115200
            UARTStopBits <= x"00";         -- bCharFormat = 1 stop bit
            UARTParity   <= x"00";         -- bParityType = none
            UARTDataBits <= x"08";         -- bDataBits   = 8

            Setup_Data_Packet_bmRequestType <= (others => '0');
            Setup_Data_Packet_bRequest <= (others => '0');
            Setup_Data_Packet_wValue <= (others => '0');
            Setup_Data_Packet_wIndex <= (others => '0');
            Setup_Data_Packet_wLength <= (others => '0');

            descriptor_bytes_sent <= (others => '0');
            descriptor_addr <= (others => '0');
            descriptor_size <= (others => '0');

            bConfigurationValue <= (others => '0');

            ack_received  <= '0';
            replay_token  <= '0';
            pop_tx_fifo_on_ack <= '0';
            pkt_desc_addr <= (others => '0');
            pkt_desc_sent <= (others => '0');

            ep0_stall          <= '0';
            desc_pkt_in_flight <= '0';

            serial_errors_pending <= (others => '0');
            serial_errors_sent    <= (others => '0');
            serial_pkt_in_flight  <= '0';

            ep1_out_accepted <= '0';
        elsif rising_edge(clk_48MHz) then
            -- One-clock pulses: default to '0'.
            tx_fifo_rd_en <= '0';
            ack_received  <= '0';
            replay_token  <= '0';
            ep1_out_accepted <= '0';

            -- Latch UART error events until a SERIAL_STATE notification carrying them is ACKed.
            serial_errors_pending <= serial_errors_pending or (bOverrun & bParity & bFraming);

            -- Number of data bytes in an OUT data packet: rx_bytes_in_message counts
            -- SYNC, PID and the 2 CRC bytes as well, so subtract 4 (and stop at 0).
            case rx_bytes_in_message is
                when "0000000"|"0000001"|"0000010"|"0000011"|"0000100" => rx_bytes_from_host <= (others => '0');
                when others => rx_bytes_from_host <= rx_bytes_in_message - "0000100";
            end case;

            case SMState is

                ----------------------------------------------------------------
                -- Waiting for a token
                ----------------------------------------------------------------
                when SM_IDLE =>
                    SMNextState <= SM_IDLE; -- After any transaction from here, come back to IDLE
                    if rx_token_event = '1' then
                        SMState <= SM_DECODE_PID;
                    end if;

                when SM_DECODE_PID =>
                    case TOKEN_PID is

                        when PID_TOKEN_SETUP => -- Start of a control transfer
                            SMState <= SM_WAIT_FOR_SETUP_REQUEST_DATA_PACKET;

                        when PID_TOKEN_OUT => -- The host wants to send us data
                            case TOKEN_ENDP Is
                                when "0000" => SMState <= SM_STALL_AFTER_DATA;   -- OUT to EP0 outside a control transfer: wait for the host's data packet, then STALL it.
                                when "0001" =>
                                    if rx_fifo_ready = '1' then
                                        SMState <= SM_GET_DATA_FROM_HOST; -- Serial data from the PC
                                    else
                                        SMState <= SM_NAK_AFTER_DATA;     -- RX FIFO full: NAK so the host retries later.
                                    end if;
                                when others => SMState <= SM_STALL_AFTER_DATA;   -- No such OUT endpoint: wait for the host's data packet, then STALL it.
                            end case;

                        when PID_TOKEN_IN => -- The host wants data from us
                            case TOKEN_ENDP Is
                                when "0000" => SMState <= SM_SEND_ZERO_LENGTH_PACKET; -- No control transfer in progress: nothing to send on EP0
                                when "0001" => SMState <= SM_SEND_DATA_TO_HOST;       -- Serial data to the PC
                                when "0010" => SMState <= SM_SEND_SERIAL_STATUS;      -- Serial state notification
                                when others => SMState <= SM_ERROR;                   -- No such IN endpoint: STALL
                            end case;

                        when others => SMState <= SM_IDLE; -- Not IN, OUT or SETUP (e.g. a stray data packet): ignore

                    end case;

                ----------------------------------------------------------------
                -- Setup stage
                ----------------------------------------------------------------
                when SM_WAIT_FOR_SETUP_REQUEST_DATA_PACKET =>
                    -- After the SETUP token the host sends an 8-byte DATA0 packet with
                    -- the request (USB 2.0 9.3). Copy the fields out of rx_message every
                    -- clock; they are valid in the clock the DATA0 packet is flagged.
                    Setup_Data_Packet_bmRequestType <= rx_message(23 downto 16); -- Byte 0
                    Setup_Data_Packet_bRequest <= rx_message(31 downto 24);      -- Byte 1
                    Setup_Data_Packet_wValue <= rx_message(47 downto 32);        -- Bytes 2-3
                    Setup_Data_Packet_wIndex <= rx_message(63 downto 48);        -- Bytes 4-5
                    Setup_Data_Packet_wLength <= rx_message(79 downto 64);       -- Bytes 6-7

                    SMNextState <= SM_PROCESS_SETUP_REQUEST;  -- After our ACK
                    ep0_stall <= '0';                         -- A new request clears any STALL
                    if rx_token_event = '1' and TOKEN_PID = PID_TOKEN_DATA0 then
                        SMState <= SM_SEND_ACK;
                    end if;

                when SM_PROCESS_SETUP_REQUEST =>

                    -- Get ready for GET_DESCRIPTOR: where the descriptor is in the ROM and
                    -- how long it is. Harmless for any other request.
                    descriptor_bytes_sent <= x"001";
                    case Descriptor_Type_Requested is
                        when W_VAL_GET_DEVICE_DESCRIPTOR            => descriptor_addr <= x"00"; descriptor_size <= x"012"; -- Device descriptor, 18 bytes
                        when W_VAL_GET_CONFIGURATION_DESCRIPTOR     => descriptor_addr <= x"14"; descriptor_size <= x"043"; -- Configuration descriptor set, 67 bytes
                        when W_VAL_GET_STRING_DESCRIPTOR            =>
                            case Descriptor_Index_Requested(1 downto 0) is
                                when "00"                           => descriptor_addr <= x"64"; descriptor_size <= x"004"; -- String 0: language ID
                                when "01"                           => descriptor_addr <= x"6E"; descriptor_size <= x"00A"; -- String 1: manufacturer
                                when "10"                           => descriptor_addr <= x"8C"; descriptor_size <= x"012"; -- String 2: product
                                when "11"                           => descriptor_addr <= x"AA"; descriptor_size <= x"008"; -- String 3: serial number
                                when others =>
                            end case;
                        when others =>
                    end case;

                    if Setup_Direction = DIR_OUT then
                        -- Control OUT transfer (host to device)
                        case Setup_Data_Packet_bRequest is
                            when USB_bRQST_CLEAR_STATUS      => SMState <= SM_WAIT_CONTROL_TRANSFER; -- Accepted, no action taken
                            when USB_bRQST_SET_FEATURE       => SMState <= SM_WAIT_CONTROL_TRANSFER; -- Accepted, no action taken
                            when USB_bRQST_SET_ADDRESS       => SMState <= SM_SET_ADDRESS;
                            when USB_bRQST_SET_DESCRIPTOR    => SMState <= SM_WAIT_CONTROL_TRANSFER; -- Accepted but ignored: the host cannot change our descriptors
                            when USB_bRQST_SET_CONFIGURATION => SMState <= SM_SET_CONFIGURATION;
                            when USB_bRQST_SET_INTERFACE     => SMState <= SM_WAIT_CONTROL_TRANSFER; -- Accepted, no action taken
                            when USB_bRQST_CDC_SET_LINE_CODING => SMState <= SM_WAIT_CONTROL_TRANSFER; -- The line coding arrives in the data stage
                            when USB_bRQST_CDC_SET_CONTROL_LINE_STATE => SMState <= SM_SET_CONTROL_LINE_STATE;
                            when others =>
                                -- Unsupported request. Don't STALL now: nothing has asked us to transmit.
                                -- Flag it, and STALL the next EP0 transaction (data stage OUT or status stage IN)
                                -- from SM_WAIT_CONTROL_TRANSFER.
                                SMState <= SM_WAIT_CONTROL_TRANSFER;
                                ep0_stall <= '1';
                        end case;
                    else
                        -- Control IN transfer (device to host). The request is decoded
                        -- when the first IN token arrives (SM_RESPOND_TO_CONTROL_IN_TOKEN).
                        SMState <= SM_WAIT_CONTROL_TRANSFER;
                    end if;

                ----------------------------------------------------------------
                -- Control OUT requests with no data stage: act on them now.
                ----------------------------------------------------------------
                when SM_SET_CONTROL_LINE_STATE =>
                    SMState <= SM_WAIT_CONTROL_TRANSFER;
                    rts <= Setup_Data_Packet_wValue(1); -- PSTN 1.2 section 6.3.12: bit 1 = RTS
                    dtr <= Setup_Data_Packet_wValue(0); -- PSTN 1.2 section 6.3.12: bit 0 = DTR

                when SM_SET_CONFIGURATION =>
                    SMState <= SM_WAIT_CONTROL_TRANSFER;
                    bConfigurationValue <= Setup_Data_Packet_wValue(7 downto 0);
                    -- PID_Toggle also resets the EP1/EP2 data PIDs while we are in this state.

                when SM_SET_ADDRESS =>
                    SMState <= SM_WAIT_CONTROL_TRANSFER;
                    -- Keep using address 0 until the status stage has been ACKed (USB 2.0 9.4.6).
                    MY_LATCHED_USB_ADDRESS <= Setup_Data_Packet_wValue(6 downto 0);

                when SM_SET_LINE_CODING =>
                    -- The data stage packet holds the 7-byte line coding (PSTN 1.2 Table 17).
                    -- rx_message: bits 15..0 are SYNC and PID, the data starts at bit 16.
                    SMState <= SM_SEND_ACK;
                    UARTBaudRate <= rx_message(47 downto 16); -- dwDTERate   (bytes 0-3)
                    UARTStopBits <= rx_message(55 downto 48); -- bCharFormat (byte 4)
                    UARTParity   <= rx_message(63 downto 56); -- bParityType (byte 5)
                    UARTDataBits <= rx_message(71 downto 64); -- bDataBits   (byte 6)

                ----------------------------------------------------------------
                -- Inside a control transfer: wait for the next token.
                ----------------------------------------------------------------
                when SM_WAIT_CONTROL_TRANSFER =>
                    SMNextState <= SM_WAIT_CONTROL_TRANSFER;
                    if rx_token_event = '1' then
                        if TOKEN_ENDP /= "0000" then
                            -- Bulk/interrupt traffic interleaved with the control transfer.
                            -- Service it, then return here (SMNextState).
                            case TOKEN_PID is
                                when PID_TOKEN_IN =>
                                    case TOKEN_ENDP is
                                        when "0001" => SMState <= SM_SEND_DATA_TO_HOST;
                                        when "0010" => SMState <= SM_SEND_SERIAL_STATUS;
                                        when others => SMState <= SM_SEND_STALL;
                                    end case;
                                when PID_TOKEN_OUT =>
                                    case TOKEN_ENDP is
                                        when "0001" =>
                                            if rx_fifo_ready = '1' then
                                                SMState <= SM_GET_DATA_FROM_HOST;
                                            else
                                                SMState <= SM_NAK_AFTER_DATA;
                                            end if;
                                        when others => SMState <= SM_STALL_AFTER_DATA;
                                    end case;
                                when others =>
                            end case;

                        elsif ep0_stall = '1' then
                            -- Unsupported request: STALL the next EP0 transaction.
                            case TOKEN_PID is
                                when PID_TOKEN_IN  => SMState <= SM_SEND_STALL;
                                when PID_TOKEN_OUT => SMState <= SM_STALL_AFTER_DATA;
                                when others =>
                            end case;

                        else
                            -- An EP0 token. Is it the data stage or the status stage?
                            -- A token in the same direction as the request is more data;
                            -- a token in the opposite direction is the status stage.
                            case TOKEN_PID is
                                when PID_TOKEN_OUT =>
                                    case Setup_Direction is
                                        when DIR_OUT => SMState <= SM_RESPOND_TO_CONTROL_OUT_TOKEN; -- Data stage of a control OUT transfer
                                        when DIR_IN  => SMState <= SM_END_CONTROL_TRANSFER;         -- Status stage of a control IN transfer
                                        when others =>
                                    end case;

                                when PID_TOKEN_IN =>
                                    case Setup_Direction is
                                        when DIR_OUT => SMState <= SM_END_CONTROL_TRANSFER;         -- Status stage of a control OUT transfer
                                        when DIR_IN  => SMState <= SM_RESPOND_TO_CONTROL_IN_TOKEN;  -- Data stage of a control IN transfer
                                        when others =>
                                    end case;

                                when others =>
                                -- Ignore stray DATA packets. SETUP is handled after the case statement.
                            end case;
                        end if;
                    end if;

                ----------------------------------------------------------------
                -- Status stage
                ----------------------------------------------------------------
                when SM_END_CONTROL_TRANSFER =>
                    SMNextState <= SM_IDLE;     -- The control transfer is over after this
                    case Setup_Direction Is
                        when DIR_IN =>
                            -- Control IN transfer: the host ends it with a zero-length
                            -- DATA1 packet after its OUT token. Wait for it, then ACK.
                            if rx_token_event = '1' then
                                SMState <= SM_SEND_ACK;
                            end if;
                        when DIR_OUT =>
                            -- Control OUT transfer: the host sent an IN token; we answer with
                            -- a ZLP (always DATA1 here) and the host ACKs it.
                            SMState <= SM_SEND_ZERO_LENGTH_PACKET;
                        when others =>
                    end case;

                ----------------------------------------------------------------
                -- Data stage
                ----------------------------------------------------------------
                when SM_RESPOND_TO_CONTROL_OUT_TOKEN =>
                    -- Control OUT data stage: wait for the host's data packet.
                    if rx_token_event = '1' then
                        case Setup_Data_Packet_bRequest is
                            when USB_bRQST_CDC_SET_LINE_CODING => SMState <= SM_SET_LINE_CODING;
                            when USB_bRQST_SET_DESCRIPTOR => SMState <= SM_SEND_ACK;   -- Data is ignored
                            when USB_bRQST_SET_FEATURE => SMState <= SM_SEND_ACK;      -- Data is ignored
                            when USB_bRQST_SET_INTERFACE => SMState <= SM_SEND_ACK;    -- Data is ignored
                            when others => SMState <= SM_ERROR;
                        end case;
                    end if;

                when SM_RESPOND_TO_CONTROL_IN_TOKEN =>
                    -- Control IN data stage: the host has sent an IN token, so send the reply.
                    case Setup_Data_Packet_bRequest is
                        when USB_bRQST_GET_DESCRIPTOR => SMState <= SM_GET_DESCRIPTOR;
                        when USB_bRQST_CDC_GET_LINE_CODING => SMState <= SM_GET_LINE_CODING;
                        when USB_bRQST_GET_CONFIGURATION => SMState <= SM_GET_CONFIGURATION;
                        when USB_bRQST_GET_INTERFACE => SMState <= SM_GET_INTERFACE;
                        when USB_bRQST_GET_STATUS => SMState <= SM_GET_STATUS;
                        when others => SMState <= SM_ERROR;   -- Unsupported: STALL
                    end case;

                ----------------------------------------------------------------
                -- Handshakes. tx_message(7 downto 0) is the PID; no data, no CRC.
                -- SM_WAIT_FOR_TX_COMPLETE then goes to SMNextState.
                ----------------------------------------------------------------
                when SM_SEND_ACK =>
                    SMState <= SM_WAIT_FOR_TX_COMPLETE;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= PID_TOKEN_HANDSHAKE_ACK;
                    tx_bits <= 8;
                    crc_bits <= 0;
                    rx_fifo_wen <= '0';     -- Ends the one-clock write pulse from SM_GET_DATA_FROM_HOST

                when SM_SEND_NACK =>
                    SMState <= SM_WAIT_FOR_TX_COMPLETE;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= PID_TOKEN_HANDSHAKE_NACK;
                    tx_bits <= 8;
                    crc_bits <= 0;

                when SM_NAK_AFTER_DATA =>
                    -- The RX FIFO has no room. Wait for the host's data packet, discard it and NAK it.
                    -- The host keeps the data and retries the OUT later.
                    if rx_token_event = '1' then
                        SMState <= SM_SEND_NACK;
                    end if;

                when SM_SEND_STALL =>
                    -- A STALL ends the transfer, so go back to IDLE afterwards.
                    SMState <= SM_WAIT_FOR_TX_COMPLETE;
                    SMNextState <= SM_IDLE;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= PID_TOKEN_STALL;
                    tx_bits <= 8;
                    crc_bits <= 0;

                when SM_STALL_AFTER_DATA =>
                    -- The host is sending a data packet after its OUT token. Wait for it,
                    -- then answer with STALL rather than talking over it.
                    if rx_token_event = '1' then
                        SMState <= SM_SEND_STALL;
                    end if;

                when SM_WAIT_FOR_TX_COMPLETE =>
                    tx_new_message_rdy <= '0';

                    if tx_complete = '1' then
                        SMState <= SMNextState;
                    end if;

                ----------------------------------------------------------------
                -- Data packets we send. Each one ends in SM_WAIT_FOR_ACK_FROM_HOST.
                ----------------------------------------------------------------
                when SM_SEND_ZERO_LENGTH_PACKET =>
                    -- A data packet with no data: just the PID and a CRC of x"0000".
                    SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= DATA_PID_EP0;
                    tx_bits <= 8;
                    crc_bits <= 16;

                when SM_GET_DESCRIPTOR =>
                    -- Start one packet (up to 8 bytes) of the descriptor.
                    pkt_desc_addr <= descriptor_addr;        -- Remember where this packet starts, in case it must be resent
                    pkt_desc_sent <= descriptor_bytes_sent;
                    descriptor_addr <= descriptor_addr + 1;  -- The ROM has one clock of latency, so start on the next address now
                    descriptor_bytes_collected_this_packet <= 0;
                    tx_message(7 downto 0) <= DATA_PID_EP0;
                    tx_bits <= 8;

                    case Descriptor_Type_Requested is
                        when W_VAL_GET_DEVICE_DESCRIPTOR | W_VAL_GET_CONFIGURATION_DESCRIPTOR | W_VAL_GET_STRING_DESCRIPTOR =>
                            -- The packet we are about to send is a descriptor packet. If the host does not ACK it,
                            -- SM_WAIT_FOR_ACK_FROM_HOST restores the descriptor position from pkt_desc_addr/pkt_desc_sent.
                            desc_pkt_in_flight <= '1';

                            if descriptor_bytes_sent > descriptor_size or descriptor_bytes_sent > unsigned(Setup_Data_Packet_wLength(11 downto 0)) then
                                -- All bytes were already sent and the last packet was a full 8 bytes, so the host is asking
                                -- for more. Answer with a zero length packet to end the data stage.
                                SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                                tx_new_message_rdy <= '1';
                                crc_bits <= 16;
                            else
                                SMState <= SM_GET_THE_DESCRIPTOR;
                            end if;
                        when W_VAL_GET_DEVICE_QUALIFIER             => SMState <= SM_SEND_STALL;   -- Full speed only: no device qualifier
                        when others                                 => SMState <= SM_ERROR;        -- Unsupported descriptor type: STALL
                    end case;

                when SM_GET_THE_DESCRIPTOR =>
                    -- Each clock in this state adds one descriptor byte to tx_message.
                    -- A packet holds at most 8 bytes (bMaxPacketSize0).
                    descriptor_bytes_collected_this_packet <= descriptor_bytes_collected_this_packet + 1;
                    descriptor_bytes_sent <= descriptor_bytes_sent + 1;
                    tx_bits <= tx_bits + 8;
                    crc_bits <= 16;

                    -- Put this clock's ROM byte into the next free byte of tx_message.
                    case descriptor_bytes_collected_this_packet is
                        when 0 => tx_message(15 downto 8) <= descriptor_data;
                        when 1 => tx_message(23 downto 16) <= descriptor_data;
                        when 2 => tx_message(31 downto 24) <= descriptor_data;
                        when 3 => tx_message(39 downto 32) <= descriptor_data;
                        when 4 => tx_message(47 downto 40) <= descriptor_data;
                        when 5 => tx_message(55 downto 48) <= descriptor_data;
                        when 6 => tx_message(63 downto 56) <= descriptor_data;
                        when 7 => tx_message(71 downto 64) <= descriptor_data;
                        when others =>
                    end case;

                    -- Send the packet when any of these is true. descriptor_bytes_sent is the
                    -- number of the byte just collected (it starts at 1).
                    if descriptor_bytes_sent = descriptor_size then
                        -- That was the last byte of the descriptor.
                        SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                        tx_new_message_rdy <= '1';
                    elsif descriptor_bytes_sent = unsigned(Setup_Data_Packet_wLength(11 downto 0)) then
                        -- That was the last byte the host asked for (wLength).
                        SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                        tx_new_message_rdy <= '1';
                    elsif descriptor_bytes_collected_this_packet = 7 then
                        -- That was the 8th byte: the packet is full.
                        SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                        tx_new_message_rdy <= '1';
                    else
                        -- Keep collecting: move the ROM on to the next byte.
                        descriptor_addr <= descriptor_addr + 1;
                    end if;

                when SM_GET_LINE_CODING =>
                    -- Reply with the current line coding, 7 bytes (PSTN 1.2 Table 17).
                    SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= DATA_PID_EP0;
                    tx_message(39 downto 8) <= UARTBaudRate;  -- dwDTERate   (bytes 0-3)
                    tx_message(47 downto 40) <= UARTStopBits; -- bCharFormat (byte 4)
                    tx_message(55 downto 48) <= UARTParity;   -- bParityType (byte 5)
                    tx_message(63 downto 56) <= UARTDataBits; -- bDataBits   (byte 6)

                    tx_bits <= 64;      -- PID + 7 bytes
                    crc_bits <= 16;

                when SM_GET_CONFIGURATION =>
                    -- Reply with the configuration value set by SET_CONFIGURATION (0 = not configured).
                    SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= DATA_PID_EP0;
                    tx_message(15 downto 8) <= bConfigurationValue;

                    tx_bits <= 16;      -- PID + 1 byte
                    crc_bits <= 16;

                when SM_GET_INTERFACE =>
                    SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= DATA_PID_EP0;
                    tx_message(15 downto 8) <= x"00"; -- Always alternate setting 0: we have no alternate settings

                    tx_bits <= 16;      -- PID + 1 byte
                    crc_bits <= 16;

                when SM_GET_STATUS =>
                    -- Reply with 2 status bytes, both 0 (USB 2.0 Figure 9-4). The recipient
                    -- (device, interface or endpoint) is not decoded; 0 is a valid answer for all of them.
                    SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= DATA_PID_EP0;
                    tx_message(15 downto 8) <= x"00"; -- Bit 0 = 0: bus powered. Bit 1 = 0: remote wakeup disabled.
                    tx_message(23 downto 16) <= x"00"; -- Reserved

                    tx_bits <= 24;      -- PID + 2 bytes
                    crc_bits <= 16;

                when SM_SEND_SERIAL_STATUS =>
                    -- EP2 IN (interrupt). The host polls this every bInterval (16 ms).
                    if serial_errors_pending = "000" then
                        -- Nothing to report: NAK the interrupt endpoint.
                        SMState <= SM_SEND_NACK;
                    else
                        -- CDC SERIAL_STATE notification (PSTN 1.2, 6.5.4): 8-byte header + 2-byte UART state bitmap.
                        SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                        tx_new_message_rdy <= '1';
                        tx_message(7 downto 0)   <= DATA_PID_EP2;
                        tx_message(15 downto 8)  <= x"A1";  -- bmRequestType: device to host, class, interface
                        tx_message(23 downto 16) <= x"20";  -- bNotification = SERIAL_STATE
                        tx_message(39 downto 24) <= x"0000"; -- wValue = 0
                        tx_message(55 downto 40) <= x"0000"; -- wIndex = communication interface 0
                        tx_message(71 downto 56) <= x"0002"; -- wLength = 2 (little endian: 02 00)
                        tx_message(79 downto 72) <= '0' & serial_errors_pending & "0000"; -- bit6 bOverRun, bit5 bParity, bit4 bFraming
                        tx_message(87 downto 80) <= x"00";
                        tx_bits  <= 88;     -- PID + 10 bytes
                        crc_bits <= 16;
                        serial_errors_sent   <= serial_errors_pending;
                        serial_pkt_in_flight <= '1';
                    end if;

                when SM_SEND_DATA_TO_HOST =>
                    -- EP1 IN (bulk): send the packet the TX FIFO has ready, or a ZLP if there is none.
                    SMState <= SM_WAIT_FOR_ACK_FROM_HOST;
                    tx_new_message_rdy <= '1';
                    tx_message(7 downto 0) <= DATA_PID_EP1;
                    tx_message(8 + tx_fifo_rd_data'length - 1 downto 8) <= tx_fifo_rd_data;
                    crc_bits <= 16;

                    if tx_fifo_empty = '0' then
                        -- A packet is ready: send PID + its valid bits.
                        tx_bits <= 8 + to_integer(tx_fifo_bits);
                        pop_tx_fifo_on_ack <= '1'; -- Pop the FIFO only once the host ACKs (see SM_WAIT_FOR_ACK_FROM_HOST)
                    else
                        -- Nothing to send: a zero length packet (PID only).
                        tx_bits <= 8;
                        pop_tx_fifo_on_ack <= '0';
                    end if;

                when SM_GET_DATA_FROM_HOST =>
                    -- EP1 OUT (bulk): the data packet is now in rx_message.
                    -- SMNextState is left as it is: SM_IDLE if we came from SM_IDLE, or
                    -- SM_WAIT_CONTROL_TRANSFER if this OUT arrived during a control transfer.
                    if rx_token_event = '1' then
                        SMState <= SM_SEND_ACK;
                        if TOKEN_PID = DATA_PID_EP1_OUT then
                            -- New packet: store it and flip the expected PID.
                            rx_fifo_wen      <= '1';
                            ep1_out_accepted <= '1';
                        end if;
                        -- Otherwise this is a retry of a packet we already stored (our ACK was lost).
                        -- ACK it again so the host moves on, but discard the data.
                    end if;

                when SM_WAIT_FOR_ACK_FROM_HOST =>
                    tx_new_message_rdy <= '0';

                    if rx_ack = '1' then
                        -- Host has the packet: commit it.
                        ack_received       <= '1';                    -- Toggles the data PID
                        tx_fifo_rd_en      <= pop_tx_fifo_on_ack;     -- Release the FIFO word only now
                        pop_tx_fifo_on_ack <= '0';
                        desc_pkt_in_flight <= '0';
                        MY_USB_ADDRESS     <= MY_LATCHED_USB_ADDRESS; -- New address takes effect only when the status stage is ACKed (USB 2.0 9.4.6)
                        SMState            <= SMNextState;

                        if serial_pkt_in_flight = '1' then
                            -- Clear only the bits that were reported. Keep any new error, including one arriving this cycle.
                            serial_errors_pending <= (serial_errors_pending and not serial_errors_sent) or (bOverrun & bParity & bFraming);
                        end if;
                        serial_pkt_in_flight <= '0';

                    elsif process_new_rx_msg = '1' then
                        -- A token instead of an ACK: the host did not get our packet
                        -- (or we missed its ACK). Undo progress, keep the toggle,
                        -- and pass the token to the state that handles it.
                        if desc_pkt_in_flight = '1' then
                            -- Only rewind the descriptor if the un-ACKed packet was a descriptor packet.
                            -- A bulk/interrupt packet interleaved with a GET_DESCRIPTOR must not rewind it.
                            descriptor_addr       <= pkt_desc_addr;
                            descriptor_bytes_sent <= pkt_desc_sent;
                        end if;
                        serial_pkt_in_flight <= '0';
                        desc_pkt_in_flight <= '0';
                        pop_tx_fifo_on_ack <= '0';
                        replay_token       <= '1';
                        SMState            <= SMNextState;
                    end if;

                when SM_ERROR =>
                    SMState <= SM_SEND_STALL;

                when others =>
                    SMState <= SM_ERROR;

            end case;

            -- A SETUP token is always accepted, whatever state we are in, and aborts any
            -- control transfer in progress (USB 2.0 8.5.3).
            if rx_token_event = '1' and TOKEN_PID = PID_TOKEN_SETUP then
                SMState            <= SM_WAIT_FOR_SETUP_REQUEST_DATA_PACKET;
                tx_new_message_rdy <= '0';
                rx_fifo_wen        <= '0';
            end if;

        end if;
    end process;

    ----------------------------------------------------------------------------
    -- FIFOs between the USB logic and the user logic
    ----------------------------------------------------------------------------
    -- TX: user writes bytes; we read whole packets of up to USB_BUFFER_SIZE bytes.
    TxFIFO : entity work.tx_fifo
    generic map
    (
        OUTPUT_DATA_WIDTH   => USB_BUFFER_SIZE * 8, -- Largest EP1 IN packet, in bits
        DEPTH               => 64                   -- Bytes the FIFO can hold
    )
    port map
    (
        rst                 => fpga_rst,
        clk                 => clk_48MHz,

        wr_en               => tx_fifo_wr_en,       -- User logic writes a byte
        din                 => tx_fifo_wr_data,
        full                => tx_fifo_full,

        rd_en               => tx_fifo_rd_en,       -- Pulsed when the host ACKs the packet: build the next one
        dout                => tx_fifo_rd_data,     -- Packet ready to send, first byte in bits 7..0
        valid_bits          => tx_fifo_bits,        -- Number of valid bits in tx_fifo_rd_data
        empty               => tx_fifo_empty        -- '1' when no packet is ready
    );

    -- RX: we write whole packets; user reads bytes.
    RxFIFO : entity work.rx_fifo
    generic map
    (
        INPUT_DATA_WIDTH    => USB_BUFFER_SIZE * 8,     -- Largest EP1 OUT packet, in bits
        DEPTH               => 64                       -- Bytes the FIFO can hold
    )
    port map
    (
        rst             => fpga_rst,
        clk             => clk_48MHz,

        wr_en           => rx_fifo_wen,                 -- Store the OUT packet in rx_message
        din             => rx_message(rx_message'left downto 16), -- The data bytes: skip SYNC (bits 7..0) and PID (bits 15..8)
        bytes           => rx_bytes_from_host,          -- Number of valid data bytes

        rd_en           => rx_fifo_rd_en,               -- User logic removes a byte
        dout            => rx_fifo_rd_data,
        empty           => rx_fifo_empty,
        ready           => rx_fifo_ready                -- Room for a full packet: if '0' we NAK OUT packets
    );

end rtl;
