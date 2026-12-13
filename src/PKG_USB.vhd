--------------------------------------------------------------------------------
-- PKG_USB
--
-- Constants shared by every block of the USB CDC (virtual COM port) device.
--
--  * Packet IDs (PIDs)    : the first byte after the SYNC field of every packet.
--                           The upper nibble is the inverse of the lower nibble,
--                           so a receiver can check the PID for errors.
--  * bRequest codes       : the request numbers carried in a SETUP packet
--                           (USB 2.0 Table 9-4, and PSTN 1.2 Table 13 for CDC).
--  * Descriptor types     : the upper byte of wValue in a GET_DESCRIPTOR request
--                           (USB 2.0 Table 9-5).
--
-- All multi-bit USB fields are sent least significant bit first, so a byte as
-- it appears on the wire reads right to left in these constants.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package PKG_USB is

    ---------------------------------------------------------------------------
    -- Direction of a control transfer (bit 7 of bmRequestType)
    ---------------------------------------------------------------------------
    constant DIR_OUT                                : std_logic := '0'; -- Host to device (control OUT transfer)
    constant DIR_IN                                 : std_logic := '1'; -- Device to host (control IN transfer)

    ---------------------------------------------------------------------------
    -- General
    ---------------------------------------------------------------------------
    -- SYNC field. On the wire it is KJKJKJKK, which NRZI-decodes to 0000_0001.
    -- Sent LSB first, so as a byte it is x"80".
    constant USB_SYNC_FIELD                         : std_logic_vector(7 downto 0) := x"80";

    -- The host signals a USB bus reset by holding SE0 (both lines low) for at
    -- least 10 ms. A device must recognise it after 2.5 us of SE0.
    -- 120 clocks at 48 MHz = 2.5 us.
    constant USB_RESET_TIME                         : unsigned(6 downto 0) := "1111000";

    -- Maximum packet size, in bytes, of EP0 and of the EP1 bulk endpoints.
    -- It sets the width of the RX/TX buffers and the wMaxPacketSize values in
    -- the descriptors. bMaxPacketSize0 in the device descriptor is also 8.
    constant USB_BUFFER_SIZE                        : integer := 8;

    ---------------------------------------------------------------------------
    -- Packet IDs (USB 2.0 Table 8-1)
    ---------------------------------------------------------------------------
    -- Token packets
    constant PID_TOKEN_OUT                          : std_logic_vector(7 downto 0) := x"E1";
    constant PID_TOKEN_IN                           : std_logic_vector(7 downto 0) := x"69";
    constant PID_TOKEN_SOF                          : std_logic_vector(7 downto 0) := x"A5"; -- Start of frame, every 1 ms
    constant PID_TOKEN_SETUP                        : std_logic_vector(7 downto 0) := x"2D";
    -- Data packets (the data toggle alternates between DATA0 and DATA1)
    constant PID_TOKEN_DATA0                        : std_logic_vector(7 downto 0) := x"C3";
    constant PID_TOKEN_DATA1                        : std_logic_vector(7 downto 0) := x"4B";
    -- Handshake packets
    constant PID_TOKEN_HANDSHAKE_ACK                : std_logic_vector(7 downto 0) := x"D2"; -- Packet received correctly
    constant PID_TOKEN_HANDSHAKE_NACK               : std_logic_vector(7 downto 0) := x"5A"; -- NAK: busy, try again later
    constant PID_TOKEN_STALL                        : std_logic_vector(7 downto 0) := x"1E"; -- Request not supported / endpoint halted

    ---------------------------------------------------------------------------
    -- Standard request codes, bRequest (USB 2.0 Table 9-4)
    ---------------------------------------------------------------------------
    constant USB_bRQST_GET_STATUS                   : std_logic_vector(7 downto 0) := x"00";
    constant USB_bRQST_CLEAR_STATUS                 : std_logic_vector(7 downto 0) := x"01"; -- CLEAR_FEATURE in the USB spec
    constant USB_bRQST_SET_FEATURE                  : std_logic_vector(7 downto 0) := x"03";
    constant USB_bRQST_SET_ADDRESS                  : std_logic_vector(7 downto 0) := x"05";
    constant USB_bRQST_GET_DESCRIPTOR               : std_logic_vector(7 downto 0) := x"06";
    constant USB_bRQST_SET_DESCRIPTOR               : std_logic_vector(7 downto 0) := x"07";
    constant USB_bRQST_GET_CONFIGURATION            : std_logic_vector(7 downto 0) := x"08";
    constant USB_bRQST_SET_CONFIGURATION            : std_logic_vector(7 downto 0) := x"09";
    constant USB_bRQST_GET_INTERFACE                : std_logic_vector(7 downto 0) := x"0A";
    constant USB_bRQST_SET_INTERFACE                : std_logic_vector(7 downto 0) := x"0B";
    constant USB_bRQST_SYNCH_FRAME                  : std_logic_vector(7 downto 0) := x"0C";

    ---------------------------------------------------------------------------
    -- CDC class request codes, bRequest (PSTN 1.2 Table 13)
    ---------------------------------------------------------------------------
    constant USB_bRQST_CDC_SET_LINE_CODING          : std_logic_vector(7 downto 0) := x"20"; -- Host sets baud rate, data bits, parity, stop bits
    constant USB_bRQST_CDC_GET_LINE_CODING          : std_logic_vector(7 downto 0) := x"21"; -- Host reads them back
    constant USB_bRQST_CDC_SET_CONTROL_LINE_STATE   : std_logic_vector(7 downto 0) := x"22"; -- Host sets RTS and DTR

    ---------------------------------------------------------------------------
    -- Descriptor types, the upper byte of wValue in GET_DESCRIPTOR (USB 2.0 Table 9-5)
    ---------------------------------------------------------------------------
    constant W_VAL_GET_DEVICE_DESCRIPTOR            : std_logic_vector(7 downto 0) := x"01";
    constant W_VAL_GET_CONFIGURATION_DESCRIPTOR     : std_logic_vector(7 downto 0) := x"02";
    constant W_VAL_GET_STRING_DESCRIPTOR            : std_logic_vector(7 downto 0) := x"03";
    -- Only high-speed capable devices have a device qualifier. We are full speed
    -- only, so we answer this request with a STALL.
    constant W_VAL_GET_DEVICE_QUALIFIER             : std_logic_vector(7 downto 0) := x"06";

end PKG_USB;
