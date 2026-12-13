local Phrases = require("Common.MessagePhrases")
local Locale = require("Source.Locale.Core")

---@type fun(value: string): string
local LOC = Locale.ApplyStringLocaleFormat

---@class Source.Configs.Messages
local Messages = {}

Messages.TEMPLATES = Phrases.TEMPLATES
Messages.WORDS = Phrases.WORDS
Messages.LAYER = "messages"
Messages.BLUEPRINT = "Data.Blueprints.Actors.BP_PlayerMessage"

function Messages.IsAllowed(templateKey, wordKey)
    return table.contains(Messages.TEMPLATES, templateKey) and table.contains(Messages.WORDS, wordKey)
end

function Messages.Format(templateKey, wordKey)
    assert(Messages.IsAllowed(templateKey, wordKey), "Unknown message phrase")
    return string.pformat(LOC(templateKey), { word = LOC(wordKey) })
end

return Messages
