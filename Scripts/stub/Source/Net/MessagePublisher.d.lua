---@meta Source.Net.MessagePublisher

---@class Source.Net.MessagePublisher.Result
---@field ok                boolean
---@field code              string
---@field message           string
---@field retryAfterSeconds integer | nil

---@class Source.Net.MessagePublisher.Listener
---@field token       integer
---@field onChanged   fun(submitting: boolean)
---@field onCompleted fun(messageId: string, result: Source.Net.MessagePublisher.Result)

---@class Source.Net.MessagePublisher.Pending
---@field owner      integer
---@field messageId  string
---@field record     Source.SceneComponents.MessageRecord
---@field reading    boolean
---@field nextReadAt number | nil
---@field retry      Engine.AsyncOperation | nil

local MessagePublisher = {}

---@param mapFile  string
---@param callback Global.Net.CallCallback
---@return Engine.AsyncOperation | nil
function MessagePublisher.List(mapFile, callback) end

--- An unresolved publish remains pending across map and scene changes.
---@return boolean
function MessagePublisher.IsPending() end

--- Retry an unresolved read after a successful connection check, respecting server retry intervals.
function MessagePublisher.Reconcile() end

--- Attach the active map without retaining callbacks from a previous map.
--- State changes reach the active map; completion reaches only the publishing map.
---@param onChanged   fun(submitting: boolean)
---@param onCompleted fun(messageId: string, result: Source.Net.MessagePublisher.Result)
---@return integer
function MessagePublisher.Attach(onChanged, onCompleted) end

--- Release a map's callbacks without cancelling or replaying its accepted publish.
---@param token integer
function MessagePublisher.Detach(token) end

--- Reserve the single publish slot and send once.
--- Indeterminate writes are confirmed by reading the saved record, never by replaying the RPC.
---@param owner     integer
---@param messageId string
---@param record    Source.SceneComponents.MessageRecord
---@return boolean
function MessagePublisher.Publish(owner, messageId, record) end

return MessagePublisher
