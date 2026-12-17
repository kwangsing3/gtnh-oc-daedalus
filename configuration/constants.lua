local constants = {
    machineAddPort = 0xADD, -- Mnemonic port number
    machineStatusPort = 0x575, -- Mnemonic port number
    autostockerLeasePort = 0xA57, -- "autostocker_claim": which host runs the autostocker on one ME network
    tabletInputTimeout = 10, -- seconds
    tabletBootUpTime = 4, -- seconds
    networkResponseTime = 3, -- seconds
    sourceHeartbeatInterval = 30, -- seconds between "source_heartbeat" messages from non-main servers
    powerReportInterval = 1, -- seconds between power reports from a non-main server to the main server
    sourceStaleTime = 90, -- seconds without any message before the main server marks a source as stale
    moduleReportInterval = 10, -- seconds between module reports (only changed values are sent)
    moduleFullReportInterval = 300, -- seconds between full module reports, to recover lost messages
    machineReadsPerUpdate = 8, -- machines read per server.update(); more machines are read in turns
    machineRoundSeconds = 5, -- a new round of machine reads starts at most this often (a round is spread over updates)
    slowMachineSeconds = 300, -- machines last seen off (OFF) or needing maintenance (BROKEN) are read only this often
    powerReadInterval = 2, -- seconds between readings of this computer's power buffer (HUD rates use a 5 s window)
    uplinkPingInterval = 15, -- seconds between pings from a non-main server to its uplink
    uplinkMissedPings = 2, -- missed pings in a row before looking for a new uplink
    uplinkRetryInterval = 10, -- seconds between searches while no uplink answers
    relayMaxHops = 8, -- a relayed report is dropped after this many relays
    relaySeenTime = 120, -- seconds a relayed report id is remembered, to drop duplicates and loops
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
