local constants = {
    machineAddPort = 0xADD, -- Mnemonic port number
    machineStatusPort = 0x575, -- Mnemonic port number
    tabletInputTimeout = 10, -- seconds
    tabletBootUpTime = 4, -- seconds
    networkResponseTime = 3, -- seconds
    sourceHeartbeatInterval = 30, -- seconds between "source_heartbeat" messages from non-main servers
    powerReportInterval = 1, -- seconds between power reports from a non-main server to the main server
    sourceStaleTime = 90, -- seconds without any message before the main server marks a source as stale
    addressesConfigFile = "configuration.addresses",
    scalesInSeconds = {
        0,
        1,
        5,
        15,
        30,
        60,
        300,
        900,
        1800,
        3600
    }
}

return constants
