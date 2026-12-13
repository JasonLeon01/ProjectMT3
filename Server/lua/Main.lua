local Net = require("Framework.Net")
local NetModule = require("Common.Enums.NetModule")
local Guest = require("Guest")
local MapMessages = require("MapMessages")

Net.RegisterModule(NetModule.GUEST, Guest)
Net.RegisterModule(NetModule.MAP_MESSAGES, MapMessages)
