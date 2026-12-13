library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

package PKG_USB is

    constant DIR_OUT                                : std_logic := '0'; -- Data Direction is Host to Device
    constant DIR_IN                                 : std_logic := '1'; -- Data Direction is Device to Host

    constant USB_SYNC_FIELD                         : std_logic_vector(7 downto 0) := x"80";
    constant USB_RESET_TIME                         : unsigned(6 downto 0) := "1111000"; -- This is equal to 2.5us with a 48 MHz clock
    constant USB_BUFFER_SIZE                        : integer := 8;
    
    -- USB PIDs --
    constant PID_TOKEN_OUT                          : std_logic_vector(7 downto 0) := x"E1";
    constant PID_TOKEN_IN                           : std_logic_vector(7 downto 0) := x"69";
    constant PID_TOKEN_SOF                          : std_logic_vector(7 downto 0) := x"A5";
    constant PID_TOKEN_SETUP                        : std_logic_vector(7 downto 0) := x"2D";
    constant PID_TOKEN_DATA0                        : std_logic_vector(7 downto 0) := x"C3";
    constant PID_TOKEN_DATA1                        : std_logic_vector(7 downto 0) := x"4B";
    constant PID_TOKEN_HANDSHAKE_ACK                : std_logic_vector(7 downto 0) := x"D2";
    constant PID_TOKEN_HANDSHAKE_NACK               : std_logic_vector(7 downto 0) := x"5A";
    constant PID_TOKEN_STALL                        : std_logic_vector(7 downto 0) := x"1E";
        
    -- USB bREQUESTS --
    constant USB_bRQST_GET_STATUS                   : std_logic_vector(7 downto 0) := x"00";
    constant USB_bRQST_CLEAR_STATUS                 : std_logic_vector(7 downto 0) := x"01";
    constant USB_bRQST_SET_FEATURE                  : std_logic_vector(7 downto 0) := x"03";
    constant USB_bRQST_SET_ADDRESS                  : std_logic_vector(7 downto 0) := x"05";
    constant USB_bRQST_GET_DESCRIPTOR               : std_logic_vector(7 downto 0) := x"06";
    constant USB_bRQST_SET_DESCRIPTOR               : std_logic_vector(7 downto 0) := x"07";
    constant USB_bRQST_GET_CONFIGURATION            : std_logic_vector(7 downto 0) := x"08";
    constant USB_bRQST_SET_CONFIGURATION            : std_logic_vector(7 downto 0) := x"09";
    constant USB_bRQST_GET_INTERFACE                : std_logic_vector(7 downto 0) := x"0A";
    constant USB_bRQST_SET_INTERFACE                : std_logic_vector(7 downto 0) := x"0B";
    constant USB_bRQST_SYNCH_FRAME                  : std_logic_vector(7 downto 0) := x"0C";
    
    -- USB bREQUESTS specific to CDC Class
    constant USB_bRQST_CDC_SET_LINE_CODING          : std_logic_vector(7 downto 0) := x"20";
    constant USB_bRQST_CDC_GET_LINE_CODING          : std_logic_vector(7 downto 0) := x"21";
    constant USB_bRQST_CDC_SET_CONTROL_LINE_STATE   : std_logic_vector(7 downto 0) := x"22";
    
    -- USB Descriptor Types --
    constant W_VAL_GET_DEVICE_DESCRIPTOR            : std_logic_vector(7 downto 0) := x"01";
    constant W_VAL_GET_CONFIGURATION_DESCRIPTOR     : std_logic_vector(7 downto 0) := x"02";
    constant W_VAL_GET_STRING_DESCRIPTOR            : std_logic_vector(7 downto 0) := x"03";
    
    constant W_VAL_GET_DEVICE_QUALIFIER             : std_logic_vector(7 downto 0) := x"06";

end PKG_USB;