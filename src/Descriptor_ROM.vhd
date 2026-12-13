library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.all;
use work.PKG_USB.all;

entity Descriptor_ROM is
generic (
    BUFFER_BYTES    : std_logic_vector(7 downto 0)
);
port(
    clk             : in std_logic;
    address         : in std_logic_vector(7 downto 0);
    data            : out std_logic_vector(7 downto 0)
);
end entity;


architecture rtl of Descriptor_ROM is 

    type mem is array (0 to 255) of std_logic_vector(7 downto 0);
    
    constant my_DescriptorRom       :       mem := (
        -----------------------
        -- DEVICE DESCRIPTOR -- -- Table 9-8 in the USB 2.0 Spec.
        -----------------------
        0   => x"12",           -- bLength = field of the device descriptor - we have 18 bytes.
        1   => x"01",           -- bDescriptorType = 0x1 means that this desciptor is the "DEVICE DESCRIPTOR"
        2   => x"00",           -- bcdUSB = USB 2.0 spec that we are supporting.
        3   => x"02",           -- bcdUSB = USB 2.0 spec that we are supporting.
        4   => x"02",           -- bDeviceClass = This is the special code for the CDC device class
        5   => x"00",           -- bDeviceSubClass = we are not using
        6   => x"00",           -- bDeviceProtocol = unused
        7   => x"08",           -- bMaxPacketSize0 = We set the maximum packet size of endpoint 0 to 8 bytes.
        8   => x"D0",           -- idVendor LSB
        9   => x"16",           -- idVendor MSB
        10  => x"5D",           -- idProduct LSB
        11  => x"14",           -- idProduct MSB
        12  => x"00",           -- bcdDevice LSB
        13  => x"01",           -- bcdDevice MSB
        14  => x"01",           -- iManufacturer -- we store the manufacturer name in string 1
        15  => x"02",           -- iProduct -- we store the product name in string 2
        16  => x"03",           -- iSerialNumber -- we store the product serial number in string 3
        17  => x"01",           -- bNumConfigurations - WE have 1 configuration in our CDC device. 
        
        -----------------------
        -- CONFIG DESCRIPTOR -- -- Table 9-10 USB 2.0 Spec
        -----------------------
        20  => x"09",           -- bLength -> We have 9 bytes in our CONFIG DESCRIPTOR
        21  => x"02",           -- bDescriptorType -> What kind of descriptor is this? 0x02 = Configuration desciptor
        22  => x"43",           -- wTotalLength LSB -> We have 67 bytes in our desciptor
        23  => x"00",           -- wTotalLength MSB -> We have 67 bytes in our desciptor
        24  => x"02",           -- bNumInterfaces -> How many interfaces does this configuration contain?
        25  => x"01",           -- bConfigurationValue -> Value to use as the argument in the SetConfiguration request to select this config
        26  => x"00",           -- iConfiguration -> String offset for the name of this configuration. We've decided to not provide one.
        27  => x"80",           -- bmAttributes -> Bus powered = 0x80, Self powered = 0xC0
        28  => x"32",           -- MaxPower (mA) in 2mA steps, A value of x"32" -> We can draw up to 100mA of current.
        
        --------------------------------------------
        -- CDC Communication Interface Descriptor --
        --------------------------------------------
        29  => x"09",           -- bLength -> We have 9 bytes in our INTERFACE DESCRIPTOR
        30  => x"04",           -- bDescriptorType -> What kind of descriptor is this? 0x04 = Interface descriptor
        31  => x"00",           -- bInterfaceNumber -> Index of this Interface
        32  => x"00",           -- bAlternateSetting -> It has no alternate Configuration
        33  => x"01",           -- bNunEndpoints -> We have one endpoint for this Interface
        34  => x"02",           -- bInterfaceClass -> 0x02 -> It is a CDC device                    -- Section 4.2 CDC120
        35  => x"02",           -- bInterfaceSubClass -> Using the Abstract Control Model (ACM)     -- Section 4.2 CDC120
        36  => x"00",           -- bInterfaceProtocol -> Not using any special protocols
        37  => x"00",           -- iInterface -> The string offset describing this interface desciptor
        
        -- Header Functional Descriptor -- Tells the host what version of the CDC spec we support.
        38  => x"05",           -- bLength -> Size of our DESCRIPTOR
        39  => x"24",           -- bDescriptorType -> Class specific desriptor which extends the Interface descriptor Table 12 CDC120
        40  => x"00",           -- bDescriptorSubType -> 0 = Header functional desciptor
        41  => x"10",           -- bCDC LSB -> We support CDC version 1.1
        42  => x"01",           -- bCDC MSB -> We support CDC version 1.1 
        
        -- Call Management Functional Descriptor -- Tells the host if this device supports telephone call management (legacy modems)
        43  => x"05",           -- bLength -> Size of our DESCRIPTOR
        44  => x"24",           -- bDescriptorType -> Class specidesriptor which extends the Interface descriptor Table 12 CDC120
        45  => x"01",           -- bDescriptorSubType -> 1 = Call management functional descriptor
        46  => x"00",           -- bmCapabilities -> This is a bit mask for call management features supported by the device. 
        47  => x"01",           -- bDataInterface -> This is the interface number of the DATA INTERFACE.
        
        -- ACM Functional Descriptor -- Tells the host what "line coding" features we support (baud, parity, stop bits) : Table 4 of PSTN120
        48  => x"04",           -- bLength -> Size of our DESCRIPTOR
        49  => x"24",           -- bDescriptorType -> Class specific desriptor which extends the Interface descriptor Table 12 CDC120
        50  => x"02",           -- bDescriptorSubType -> 0x02 = Abstract Control Management DESCRIPTOR
        51  => x"02",           -- bmCapabilities -> Support : Set_Line_Coding, Get_Line_Coding, Set_Control_Line_State, Set_Serial_State
        
        -- Union Functional Descriptor -- Tells the host the CDC interface index as well as the data interface index.
        52  => x"05",           -- bLength -> Size of our DESCRIPTOR
        53  => x"24",           -- bDescriptorType -> Class specific desriptor which extends the Interface descriptor Table 12 CDC120 
        54  => x"06",           -- bDescriptorSubType -> 0x06 = Union Functional Descriptor
        55  => x"00",           -- bMasterInterface -> This is the index of the control interface (CDC), which happens to be index 0.
        56  => x"01",           -- bSlaveInterface0 -> This is the index of the data interface, which happens to be index 1.
        
        -- Notification Interrupt IN Endpoint Descriptor --
        57  => x"07",           -- bLength -> Size of our DESCRIPTOR
        58  => x"05",           -- bDescriptorType -> 0x05 -> Means this is an endpoint DESCRIPTOR
        59  => x"82",           -- bEndPointAddress : 0x82 means that this is an IN endpoint, with an address of 0x2
        60  => x"03",           -- bmAttributes -> Interrupt Endpoint -> Table 9-13 of the USB 2.0 Spec
        61  => x"10",           -- wMaxPacketSize LSB -- 16 bytes, so the 10-byte SERIAL_STATE notification fits in one packet
        62  => x"00",           -- wMaxPacketSize MSB --
        63  => x"10",           -- bInterval - We tell the host to poll this endpoint every 16ms.
        
        ----------------------------------------
        -- CDC Bulk Data Interface Descriptor --
        ----------------------------------------
        64  => x"09",           -- bLength -> Size of our DESCRIPTOR
        65  => x"04",           -- bDescriptorType -> What kind of descriptor is this? 0x04 = Interface descriptor
        66  => x"01",           -- bInterfaceNumber -> Index of the data Interface
        67  => x"00",           -- bAlternateSetting -> Not using an alternate Configuration
        68  => x"02",           -- bNunEndpoints -> We have 2 endpoints attached to this Interface
        69  => x"0A",           -- bInterfaceClass -> 0xA -> CDC data
        70  => x"00",           -- bInterfaceSubClass -> Not used.
        71  => x"00",           -- bInterfaceProtocol -> Not used.
        72  => x"00",           -- iInterface -> Not used.
        
        -- Endpoint Bulk Out Descriptor --
        73  => x"07",           -- bLength -> Size of our DESCRIPTOR
        74  => x"05",           -- bDescriptorType -> 0x05 -> Means this is an endpoint DESCRIPTOR
        75  => x"01",           -- bEndPointAddress : 0x01 means that this is an OUT endpoint, with an address of 0x1
        76  => x"02",           -- bmAttributes -> Bulk Endpoint
        77  => BUFFER_BYTES,    -- wMaxPacketSize LSB --
        78  => x"00",           -- wMaxPacketSize MSB --
        79  => x"00",           -- bInterval - Not used because we are a bulk endpoint.
        
        -- Endpoint Bulk IN descriptor --
        80  => x"07",           -- bLength -> Size of our DESCRIPTOR
        81  => x"05",           -- bDescriptorType -> 0x05 -> Means this is an endpoint DESCRIPTOR
        82  => x"81",           -- bEndPointAddress : 0x81 means that this is an IN endpoint, with an address of 0x1
        83  => x"02",           -- bmAttributes -> Bulk Endpoint
        84  => BUFFER_BYTES,    -- wMaxPacketSize LSB --
        85  => x"00",           -- wMaxPacketSize MSB --
        86  => x"00",           -- bInterval - Not used because we are a bulk endpoint.
        
        
        ------------------------
        -- STRING DESCRIPTORS --
        ------------------------
        -- STRING DESCRIPTOR AT STRING INDEX 0 -> Language ID Descriptor
        100 => x"04",           -- bLength -> Size of our DESCRIPTOR
        101 => x"03",           -- bDescriptorType -> 0x03 -> Means this is a String DESCRIPTOR
        102 => x"09",           -- wLANGID LSB -> 0x0409 (English - United States)
        103 => x"04",           -- wLANGID MSB -> 0x0409 (English - United States)
        
        -- STRING DESCRIPTOR AT STRING INDEX 1 -> Manufacturer String ("FPGA")
        110 => x"0A",           -- bLength -> Size of our DESCRIPTOR
        111 => x"03",           -- bDescriptorType -> 0x03 -> Means this is a String DESCRIPTOR
        112 => x"46",           -- F
        113 => x"00",           -- ^ MSB
        114 => x"50",           -- P
        115 => x"00",           -- ^ MSB
        116 => x"47",           -- G
        117 => x"00",           -- ^ MSB
        118 => x"41",           -- A
        119 => x"00",           -- ^ MSB

        -- STRING DESCRIPTOR AT STRING INDEX 2 -> Product Name String ("USB COURSE")
        140 => x"16",           -- bLength -> Size of our DESCRIPTOR
        141 => x"03",           -- bDescriptorType -> 0x03 -> Means this is a String DESCRIPTOR
        142 => x"55",           -- U 
        143 => x"00",           -- ^ MSB
        144 => x"53",           -- S 
        145 => x"00",           -- ^ MSB
        146 => x"42",           -- B 
        147 => x"00",           -- ^ MSB
        148 => x"20",           -- Space
        149 => x"00",           -- ^ MSB
        150 => x"43",           -- C 
        151 => x"00",           -- ^ MSB
        152 => x"4F",           -- O 
        153 => x"00",           -- ^ MSB
        154 => x"55",           -- U 
        155 => x"00",           -- ^ MSB
        156 => x"52",           -- R 
        157 => x"00",           -- ^ MSB
        158 => x"53",           -- S 
        159 => x"00",           -- ^ MSB
        160 => x"45",           -- E 
        161 => x"00",           -- ^ MSB
        
        -- STRING DESCRIPTOR AT STRING INDEX 3 -> Serial Number String ("123")
        170 => x"08",           -- bLength -> Size of our DESCRIPTOR
        171 => x"03",           -- bDescriptorType -> 0x03 -> Means this is a String DESCRIPTOR
        172 => x"31",           -- 1 
        173 => x"00",           -- ^ MSB
        174 => x"32",           -- 2 
        175 => x"00",           -- ^ MSB
        176 => x"33",           -- 3 
        177 => x"00",           -- ^ MSB
        
        others => x"00"         -- Initialise the unused locations to zero.
    );
    

begin

    ROM:process(clk)
    begin
        if rising_edge(clk) then
            data <= my_DescriptorRom(to_integer(unsigned(address)));
        end if;
    end process;
    
    
    
end rtl;