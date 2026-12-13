--------------------------------------------------------------------------------
-- Descriptor_ROM
--
-- Holds every USB descriptor the device sends to the host during enumeration.
-- A descriptor is just a list of bytes that tells the host what the device
-- is and how to talk to it.
--
-- ROM address map (USB_Top_Level holds the same start addresses and sizes):
--
--   Address     Size  Descriptor
--   0   (0x00)   18   Device descriptor
--   20  (0x14)   67   Configuration descriptor, with all the interface,
--                     CDC functional and endpoint descriptors after it
--   100 (0x64)    4   String 0: supported language (US English)
--   110 (0x6E)   10   String 1: manufacturer  "FPGA"
--   140 (0x8C)   18   String 2: product       "FPGA USB"
--   170 (0xAA)    8   String 3: serial number "123"
--
-- The device appears as a CDC ACM device (a virtual COM port) with two
-- interfaces:
--   Interface 0 (communication): EP2 IN, interrupt, for serial state
--                                 notifications.
--   Interface 1 (data)         : EP1 OUT, bulk, host -> device data.
--                                 EP1 IN,  bulk, device -> host data.
--
-- Multi-byte fields are little-endian (LSB at the lower address).
-- String descriptors are UTF-16LE: two bytes per character.
--
-- The output is registered, so data is valid one clock after address.
-- This lets the synthesis tool put the ROM in block RAM.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.PKG_USB.all;

entity Descriptor_ROM is
generic (
    BUFFER_BYTES    : std_logic_vector(7 downto 0)  -- wMaxPacketSize of the EP1 bulk endpoints
);
port(
    clk             : in std_logic;
    address         : in std_logic_vector(7 downto 0);
    data            : out std_logic_vector(7 downto 0)  -- Byte at address, one clock later
);
end entity;


architecture rtl of Descriptor_ROM is

    type mem is array (0 to 255) of std_logic_vector(7 downto 0);

    constant my_DescriptorRom       :       mem := (
        -----------------------
        -- DEVICE DESCRIPTOR -- USB 2.0 Table 9-8
        -----------------------
        0   => x"12",           -- bLength            : 18 bytes
        1   => x"01",           -- bDescriptorType    : 0x01 = DEVICE
        2   => x"00",           -- bcdUSB LSB         : USB 2.00
        3   => x"02",           -- bcdUSB MSB
        4   => x"02",           -- bDeviceClass       : 0x02 = Communications Device Class (CDC)
        5   => x"00",           -- bDeviceSubClass    : not used
        6   => x"00",           -- bDeviceProtocol    : not used
        7   => x"08",           -- bMaxPacketSize0    : EP0 packets are up to 8 bytes
        8   => x"D0",           -- idVendor LSB       : 0x16D0
        9   => x"16",           -- idVendor MSB
        10  => x"5D",           -- idProduct LSB      : 0x145D
        11  => x"14",           -- idProduct MSB
        12  => x"00",           -- bcdDevice LSB      : device release 1.00
        13  => x"01",           -- bcdDevice MSB
        14  => x"01",           -- iManufacturer      : string 1
        15  => x"02",           -- iProduct           : string 2
        16  => x"03",           -- iSerialNumber      : string 3
        17  => x"01",           -- bNumConfigurations : 1

        -------------------------------
        -- CONFIGURATION DESCRIPTOR  -- USB 2.0 Table 9-10
        -------------------------------
        -- The host reads this and everything after it, up to wTotalLength bytes.
        20  => x"09",           -- bLength             : 9 bytes
        21  => x"02",           -- bDescriptorType     : 0x02 = CONFIGURATION
        22  => x"43",           -- wTotalLength LSB    : 67 bytes in total (addresses 20 to 86)
        23  => x"00",           -- wTotalLength MSB
        24  => x"02",           -- bNumInterfaces      : 2 (communication + data)
        25  => x"01",           -- bConfigurationValue : SET_CONFIGURATION(1) selects this configuration
        26  => x"00",           -- iConfiguration      : no string
        27  => x"80",           -- bmAttributes        : bus powered (0x80), no remote wakeup. Self powered would be 0xC0.
        28  => x"32",           -- bMaxPower           : in 2 mA units, 0x32 = 100 mA

        -----------------------------------------------------------
        -- INTERFACE 0: CDC COMMUNICATION INTERFACE -- USB 2.0 Table 9-12
        -----------------------------------------------------------
        29  => x"09",           -- bLength            : 9 bytes
        30  => x"04",           -- bDescriptorType    : 0x04 = INTERFACE
        31  => x"00",           -- bInterfaceNumber   : 0
        32  => x"00",           -- bAlternateSetting  : 0 (no alternate settings)
        33  => x"01",           -- bNumEndpoints      : 1 (the EP2 IN notification endpoint)
        34  => x"02",           -- bInterfaceClass    : 0x02 = Communications             (CDC 1.2 Table 3)
        35  => x"02",           -- bInterfaceSubClass : 0x02 = Abstract Control Model (ACM) (CDC 1.2 Table 4)
        36  => x"00",           -- bInterfaceProtocol : no class-specific protocol
        37  => x"00",           -- iInterface         : no string

        -- Header Functional Descriptor (CDC 1.2 Table 15): the CDC version we follow.
        38  => x"05",           -- bFunctionLength    : 5 bytes
        39  => x"24",           -- bDescriptorType    : 0x24 = CS_INTERFACE (class-specific interface)
        40  => x"00",           -- bDescriptorSubtype : 0x00 = Header
        41  => x"10",           -- bcdCDC LSB         : CDC 1.10
        42  => x"01",           -- bcdCDC MSB

        -- Call Management Functional Descriptor (PSTN 1.2 Table 3): for modems that
        -- handle phone calls. We do not do call management.
        43  => x"05",           -- bFunctionLength    : 5 bytes
        44  => x"24",           -- bDescriptorType    : 0x24 = CS_INTERFACE
        45  => x"01",           -- bDescriptorSubtype : 0x01 = Call Management
        46  => x"00",           -- bmCapabilities     : no call management
        47  => x"01",           -- bDataInterface     : interface 1 is the data interface

        -- Abstract Control Management Functional Descriptor (PSTN 1.2 Table 4):
        -- which ACM requests we support.
        48  => x"04",           -- bFunctionLength    : 4 bytes
        49  => x"24",           -- bDescriptorType    : 0x24 = CS_INTERFACE
        50  => x"02",           -- bDescriptorSubtype : 0x02 = Abstract Control Management
        51  => x"02",           -- bmCapabilities     : bit 1 = SET_LINE_CODING, GET_LINE_CODING,
                                --                      SET_CONTROL_LINE_STATE and the SERIAL_STATE notification

        -- Union Functional Descriptor (CDC 1.2 Table 16): groups the two interfaces
        -- into one function.
        52  => x"05",           -- bFunctionLength    : 5 bytes
        53  => x"24",           -- bDescriptorType    : 0x24 = CS_INTERFACE
        54  => x"06",           -- bDescriptorSubtype : 0x06 = Union
        55  => x"00",           -- bControlInterface  : interface 0 (communication)
        56  => x"01",           -- bSubordinateInterface0 : interface 1 (data)

        -- Endpoint descriptor: EP2 IN, interrupt (USB 2.0 Table 9-13).
        -- Carries SERIAL_STATE notifications (UART errors) to the host.
        57  => x"07",           -- bLength            : 7 bytes
        58  => x"05",           -- bDescriptorType    : 0x05 = ENDPOINT
        59  => x"82",           -- bEndpointAddress   : bit 7 = 1 (IN), endpoint number 2
        60  => x"03",           -- bmAttributes       : 0x03 = interrupt
        61  => x"10",           -- wMaxPacketSize LSB : 16 bytes, so the 10-byte SERIAL_STATE notification fits in one packet
        62  => x"00",           -- wMaxPacketSize MSB
        63  => x"10",           -- bInterval          : poll every 16 ms (16 frames)

        -------------------------------------------------
        -- INTERFACE 1: CDC DATA INTERFACE -- USB 2.0 Table 9-12
        -------------------------------------------------
        64  => x"09",           -- bLength            : 9 bytes
        65  => x"04",           -- bDescriptorType    : 0x04 = INTERFACE
        66  => x"01",           -- bInterfaceNumber   : 1
        67  => x"00",           -- bAlternateSetting  : 0 (no alternate settings)
        68  => x"02",           -- bNumEndpoints      : 2 (EP1 OUT and EP1 IN)
        69  => x"0A",           -- bInterfaceClass    : 0x0A = CDC Data
        70  => x"00",           -- bInterfaceSubClass : not used
        71  => x"00",           -- bInterfaceProtocol : not used
        72  => x"00",           -- iInterface         : no string

        -- Endpoint descriptor: EP1 OUT, bulk. Serial data from the host.
        73  => x"07",           -- bLength            : 7 bytes
        74  => x"05",           -- bDescriptorType    : 0x05 = ENDPOINT
        75  => x"01",           -- bEndpointAddress   : bit 7 = 0 (OUT), endpoint number 1
        76  => x"02",           -- bmAttributes       : 0x02 = bulk
        77  => BUFFER_BYTES,    -- wMaxPacketSize LSB : USB_BUFFER_SIZE (8) bytes
        78  => x"00",           -- wMaxPacketSize MSB
        79  => x"00",           -- bInterval          : ignored for bulk endpoints

        -- Endpoint descriptor: EP1 IN, bulk. Serial data to the host.
        80  => x"07",           -- bLength            : 7 bytes
        81  => x"05",           -- bDescriptorType    : 0x05 = ENDPOINT
        82  => x"81",           -- bEndpointAddress   : bit 7 = 1 (IN), endpoint number 1
        83  => x"02",           -- bmAttributes       : 0x02 = bulk
        84  => BUFFER_BYTES,    -- wMaxPacketSize LSB : USB_BUFFER_SIZE (8) bytes
        85  => x"00",           -- wMaxPacketSize MSB
        86  => x"00",           -- bInterval          : ignored for bulk endpoints


        ---------------------------------------------
        -- STRING DESCRIPTORS -- USB 2.0 Table 9-15 and 9-16
        ---------------------------------------------
        -- String 0: the list of languages the strings are in.
        100 => x"04",           -- bLength            : 4 bytes
        101 => x"03",           -- bDescriptorType    : 0x03 = STRING
        102 => x"09",           -- wLANGID[0] LSB     : 0x0409 = English (United States)
        103 => x"04",           -- wLANGID[0] MSB

        -- String 1: manufacturer, "FPGA"
        110 => x"0A",           -- bLength            : 2 + 4 characters x 2 bytes = 10
        111 => x"03",           -- bDescriptorType    : 0x03 = STRING
        112 => x"46",           -- 'F'
        113 => x"00",
        114 => x"50",           -- 'P'
        115 => x"00",
        116 => x"47",           -- 'G'
        117 => x"00",
        118 => x"41",           -- 'A'
        119 => x"00",

        -- String 2: product, "FPGA USB"
        140 => x"12",           -- bLength            : 2 + 8 characters x 2 bytes = 18
        141 => x"03",           -- bDescriptorType    : 0x03 = STRING
        142 => x"46",           -- 'F'
        143 => x"00",
        144 => x"50",           -- 'P'
        145 => x"00",
        146 => x"47",           -- 'G'
        147 => x"00",
        148 => x"41",           -- 'A'
        149 => x"00",
        150 => x"20",           -- ' '
        151 => x"00",
        152 => x"55",           -- 'U'
        153 => x"00",
        154 => x"53",           -- 'S'
        155 => x"00",
        156 => x"42",           -- 'B'
        157 => x"00",

        -- String 3: serial number, "123"
        170 => x"08",           -- bLength            : 2 + 3 characters x 2 bytes = 8
        171 => x"03",           -- bDescriptorType    : 0x03 = STRING
        172 => x"31",           -- '1'
        173 => x"00",
        174 => x"32",           -- '2'
        175 => x"00",
        176 => x"33",           -- '3'
        177 => x"00",

        others => x"00"         -- Unused locations
    );


begin

    ROM:process(clk)
    begin
        if rising_edge(clk) then
            data <= my_DescriptorRom(to_integer(unsigned(address)));
        end if;
    end process;


end rtl;
