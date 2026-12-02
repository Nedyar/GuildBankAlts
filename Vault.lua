-- Vault.lua: what the guild vault, the game's own guild bank, holds, tab by
-- tab, for the Bank subtab (BankView.lua) to show it as one more bank.
--
-- Any member at a guild vault reads it. The game gives a tab's items only
-- once asked for (QueryGuildBankTab), so the tabs their rank may view are
-- asked for one at a time, and those it answered for are read (again at
-- each change while the vault is open). The member keeps them in their
-- record (gv, see Pack.lua), with their rank's name and which tabs it may
-- view. Of each tab, the newest read is the one shown, and a member drops
-- their read of a tab once another member's newer one is known: the guild
-- keeps one read of each tab, its last.
-- Each member sees the tabs their rank may view in the game, as the newest
-- read by a member of their rank tells (the guild master sees every tab):
-- none until a member of their rank has read the vault with the addon.
-- What a member may not see still reaches their client with the sync (no
-- addon can keep it from them); the addon does not show it.
local _, ns = ...
local Data, Pack = ns.Data, ns.Pack
local LIMITS = Pack.LIMITS

local Vault = {}
ns.Vault = Vault

Vault.SLOTS = LIMITS.vaultSlots

local QUERY_DELAY = 2     -- seconds after the vault opens, when its tabs are known
local QUERY_TIMEOUT = 3   -- seconds to wait for the game to answer for a tab
local QUERY_GAP = 0.3     -- seconds between its answer and asking for the next
local READ_DELAY = 0.3    -- seconds after the game's last answer
local PRUNE_DELAY = 2
local RESTAMP = 3600      -- a read alike the last is kept again after this long

local open = false
local visit = 0           -- counts the vault's openings and closings
local queue, waiting, answered = {}, nil, {}

-- A tab's bit in a set of tabs (vw).
local function Bit(index)
    return 2 ^ (index - 1)
end

function Vault.Has(tabs, index)
    return math.floor((tabs or 0) / Bit(index)) % 2 == 1
end

-- Reading -------------------------------------------------------------------------------

-- The vault's tabs as the game tells them while it is open: { { name, icon,
-- viewable }... } (none until it knows them).
local function Tabs()
    local tabs = {}
    local count = ns.Number(ns.Try(GetNumGuildBankTabs)) or 0
    for index = 1, math.min(count, LIMITS.tabs) do
        local name, icon, viewable = ns.Try(GetGuildBankTabInfo, index)
        icon = ns.Number(icon)
        tabs[index] = {
            name = Data.CleanName(ns.Plain(name), LIMITS.text) or "",
            icon = icon and icon > 0 and icon < 2 ^ 32 and math.floor(icon) or 0,
            viewable = ns.Plain(viewable) == true,
        }
    end
    return tabs
end

-- A tab's slots, as the game last gave them: { [slot] = { i, n, s } }.
local function ReadTab(index)
    local slots = {}
    for slot = 1, Vault.SLOTS do
        local _, count = ns.Try(GetGuildBankItemInfo, index, slot)
        count = ns.Number(count)
        local itemString = ns.Bank.ItemString(ns.Plain(ns.Try(GetGuildBankItemLink, index, slot)))
        local itemID = itemString and tonumber(itemString:match("^item:(%d+)"))
        if itemID and itemID > 0 and count and count > 0 then
            slots[slot] = { i = itemID, n = math.min(math.floor(count), 1000000), s = ns.Bank.Meaningful(itemString) }
        end
    end
    return slots
end

-- The members' vault reads we may use: { [GUID] = gv }.
local function Reads(guild)
    local reads = {}
    for guid, record in pairs(guild and guild.members or {}) do
        if record.gv and Data.IsShareable(record) and ns.Roster.IsKnownGUID(guid) then
            reads[guid] = record.gv
        end
    end
    return reads
end

-- Of each tab, the newest read: { [tab] = { read, by = its member's GUID } }.
local function Newest(reads)
    local newest = {}
    for guid, vault in pairs(reads) do
        for index, tab in pairs(vault.tb) do
            local best = newest[index]
            if not best or tab.t > best.read.t or (tab.t == best.read.t and guid < best.by) then
                newest[index] = { read = tab, by = guid }
            end
        end
    end
    return newest
end

-- Our read without the tabs another member has a newer read of; nil when
-- none goes.
local function Pruned(vault, newest)
    local kept, dropped = {}, false
    for index, tab in pairs(vault.tb) do
        local best = newest[index]
        if best and best.by ~= ns.playerGUID and best.read.t > tab.t then
            dropped = true
        else
            kept[index] = tab
        end
    end
    if dropped then
        return { rt = vault.rt, rk = vault.rk, vw = vault.vw, nt = vault.nt, tb = kept }
    end
end

local function Indexes(vault, descending)
    local list = {}
    for index in pairs(vault.tb) do
        list[#list + 1] = index
    end
    table.sort(list, function(a, b)
        return descending and a > b or (not descending and a < b)
    end)
    return list
end

-- Keeps a read within what a record may hold: the item strings go, from the
-- last tab up (its items then show as their plain kind), then whole tabs.
local function Fit(vault)
    for _, index in ipairs(Indexes(vault, true)) do
        if Pack.VaultSize(vault) <= LIMITS.vault then
            return
        end
        local tab = vault.tb[index]
        local slots = {}
        for slot, item in pairs(tab.s) do
            slots[slot] = { i = item.i, n = item.n }
        end
        vault.tb[index] = { t = tab.t, n = tab.n, ic = tab.ic, s = slots }
    end
    for _, index in ipairs(Indexes(vault, true)) do
        if Pack.VaultSize(vault) <= LIMITS.vault then
            return
        end
        vault.tb[index] = nil
    end
end

-- Our rank's name as kept in a read, if it can be.
local function OwnRank()
    local rank = ns.Ranks.RankKey(ns.playerGUID)
    if rank and rank ~= "" and #rank <= LIMITS.rankName and not rank:find("[|%c]") then
        return rank
    end
end

-- Brings our read up to date while the vault is open: our rank and the
-- tabs it may view, and the tabs the game answered for, but those another
-- member's recent read already tells as they are.
function Vault.Read()
    if not open then
        return
    end
    local record = Data.GetOwnRecord(true)
    if not record or not Data.IsShareable(record) then
        return
    end
    local tabs = Tabs()
    if #tabs == 0 then
        return
    end
    local now = ns.Now()
    local viewable = 0
    for index, tab in ipairs(tabs) do
        if tab.viewable then
            viewable = viewable + Bit(index)
        end
    end
    local old = record.gv
    local vault = { rt = old and old.rt or now, rk = OwnRank(), vw = viewable, nt = #tabs, tb = {} }
    for index, tab in pairs(old and old.tb or {}) do
        vault.tb[index] = tab
    end
    local newest = Newest(Reads(Data.CurrentGuild(false)))
    local read = 0
    for index in pairs(answered) do
        local info = tabs[index]
        if info and info.viewable then
            local tab = { n = info.name, ic = info.icon, s = ReadTab(index) }
            local best = newest[index] and newest[index].read
            if not (best and now - best.t < RESTAMP and best.n == tab.n and best.ic == tab.ic and ns.Same(best.s, tab.s)) then
                tab.t = now
                vault.tb[index] = tab
                newest[index] = { read = tab, by = ns.playerGUID }
                read = read + 1
            end
        end
    end
    vault = Pruned(vault, newest) or vault
    if read > 0 or not old or old.rk ~= vault.rk or old.vw ~= vault.vw or old.nt ~= vault.nt or now - old.rt >= RESTAMP then
        vault.rt = now
    end
    Fit(vault)
    if old and ns.Same(old, vault) then
        return
    end
    record.gv = vault
    ns.Log.Trim(record)
    Data.TouchOwn(record)
    ns.Debug("guild vault: %d tabs read", read)
end

-- Drops our reads of the tabs another member has a newer read of.
function Vault.Prune()
    local record = Data.GetOwnRecord(false)
    if not record or not record.gv or not Data.IsShareable(record) then
        return
    end
    local vault = Pruned(record.gv, Newest(Reads(Data.CurrentGuild(false))))
    if vault then
        record.gv = vault
        Data.TouchOwn(record)
        ns.Debug("guild vault: newer reads known, ours dropped")
    end
end

-- Asking the game for the tabs ---------------------------------------------------------------

-- Asks for the next tab in the queue: it is read once the game answers, and
-- the next one asked for then, or after a while without an answer.
local function QueryNext()
    waiting = nil
    local index = table.remove(queue, 1)
    if not open or not index then
        return
    end
    waiting = index
    ns.Try(QueryGuildBankTab, index)
    local at = visit
    C_Timer.After(QUERY_TIMEOUT, function()
        if visit == at and waiting == index then
            QueryNext()
        end
    end)
end

-- The game gave a tab's items (the one asked for, or a change).
local function Answered()
    if not open then
        return
    end
    if waiting then
        answered[waiting] = true
        waiting = nil
        local at = visit
        C_Timer.After(QUERY_GAP, function()
            if visit == at and not waiting then
                QueryNext()
            end
        end)
    end
    ns.Debounce("VaultRead", READ_DELAY, Vault.Read)
end

local function Opened()
    if open then
        return
    end
    open = true
    visit = visit + 1
    queue, waiting, answered = {}, nil, {}
    local at = visit
    C_Timer.After(QUERY_DELAY, function()
        if visit ~= at then
            return
        end
        for index, tab in ipairs(Tabs()) do
            if tab.viewable then
                queue[#queue + 1] = index
            end
        end
        -- Our rank and the tabs it may view, even with none to read.
        Vault.Read()
        QueryNext()
    end)
end

local function Closed()
    if open then
        open = false
        visit = visit + 1
        queue, waiting = {}, nil
    end
end

-- What the Bank subtab shows ------------------------------------------------------------

-- What we may see of the vault: nil when no member has read it with the
-- addon; else { known = whether we know which tabs our rank may view, any =
-- whether it may view any, tabs = { { index, name, icon, t, slots }... }
-- the tabs we may see that a member read, in order }. The guild master
-- sees every tab.
function Vault.View(guild)
    local reads = Reads(guild)
    if next(reads) == nil then
        return nil
    end
    local master = ns.playerGUID ~= nil and ns.Ranks.IsGM(ns.playerGUID)
    local rank = ns.Ranks.RankKey(ns.playerGUID)
    local viewable, knownAt
    for _, vault in pairs(reads) do
        if rank and vault.rk == rank and (not knownAt or vault.rt > knownAt) then
            knownAt, viewable = vault.rt, vault.vw
        end
    end
    local view = { known = master or knownAt ~= nil, any = master or (viewable or 0) > 0, tabs = {} }
    local newest = Newest(reads)
    for index = 1, LIMITS.tabs do
        local best = newest[index]
        if best and (master or Vault.Has(viewable, index)) then
            local read = best.read
            view.tabs[#view.tabs + 1] = { index = index, name = read.n, icon = read.ic, t = read.t, slots = read.s }
        end
    end
    return view
end

function Vault.Init()
    local frame = CreateFrame("Frame")
    ns.RegisterEvents(frame, "GUILDBANKBAGSLOTS_CHANGED")
    frame:SetScript("OnEvent", Answered)
    ns.On("GuildBankOpened", Opened)
    ns.On("GuildBankClosed", Closed)
    ns.On("DataChanged", function()
        ns.Debounce("VaultPrune", PRUNE_DELAY, Vault.Prune)
    end)
end
