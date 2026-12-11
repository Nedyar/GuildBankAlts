-- Log.lua: what comes into the guild's bank and what goes out of it, as a
-- log like the game's own guild bank log (its Log and Money Log tabs). The
-- Log subtab shows it (LogView.lua). It has two sources, told apart:
--   - the bank characters: each one's client writes down the items and
--     money it trades and mails, both ways, and with whom, in its record
--     (lg, see Pack.lua). Deliveries.lua reads the trades and the mail;
--   - the guild vault, the game's own guild bank: any member at a guild
--     vault reads its log as the game gives it (the last entries of each
--     tab and of its money, with how long ago to the hour) and keeps it in
--     their record (gl), together with what the guild knew of it before,
--     so the log reaches further back than the game's.
-- The same vault entry read by several members, or twice, is told once.
-- Each of the vault's logs (its money's, each tab's) is a sequence the game
-- gives the end of: a read is placed where its start meets what was known,
-- entry by entry (Log.MergeVault). Copies merged before this (Log.FORMAT)
-- placed each entry on its own, and took some for new: they are cleaned of
-- them when read (Log.CleanCopy).
-- A bank character that puts money into the vault or takes it out writes it
-- down too (via Log.VAULT), with the money it had: the vault's line then
-- tells both, and the bank character's is not listed apart (see Log.Lines).
-- Money one bank character gives another, by trade or mail, is in both
-- logs too: the giver's line tells both, the taker's is not listed apart.
local _, ns = ...
local Data, Pack = ns.Data, ns.Pack
local LIMITS = Pack.LIMITS

local Log = {}
ns.Log = Log

Log.IN, Log.OUT = 1, 2
Log.TRADE, Log.MAIL, Log.COD, Log.RETURNED, Log.VAULT, Log.POSTAGE = 1, 2, 3, 4, 5, 6
Log.VAULT_TYPES = Pack.VAULT_TYPES

local HOUR, DAY = 3600, 86400
-- How far apart two reads of the same vault entry may place it: the game
-- gives its age in whole hours, and in months for old ones.
local SAME_ENTRY, SAME_OLD_ENTRY, OLD = 2 * HOUR, 3 * DAY, 30 * DAY
-- How far a bank character's own time of its money at the vault may be from
-- the vault's: the vault's is off by half an hour at most.
local PAIR_GAP = HOUR
-- Money one bank character gives another: both write down a trade at once,
-- each when its own client is told, by the server's clock; a mail is taken
-- after it was sent, while the game keeps it (30 days).
local TRADE_GAP, MAIL_LIFE = 5 * 60, 31 * DAY
-- Our record may be filled up to this many bytes; the oldest entries go
-- first (see Pack.MAX_RECORD).
local RECORD_BUDGET = 16000
local QUERY_DELAY = 2       -- seconds after the vault opens, when its tabs are known
local READ_DELAY = 1        -- seconds after the game's last answer

-- Keeping our record within its size ------------------------------------------

-- Drops the oldest entries of our logs beyond their limits, then beyond
-- what our record may weigh.
function Log.Trim(record, guid)
    local bank = record.lg
    local vault = record.gl and record.gl.e
    while bank and #bank > LIMITS.log do
        table.remove(bank, 1)
    end
    while vault and #vault > LIMITS.guildLog do
        table.remove(vault, 1)
    end
    while (bank and bank[1] or vault and vault[1]) and Pack.RecordSize(guid or ns.playerGUID, record) > RECORD_BUDGET do
        if bank and bank[1] and not (vault and vault[1] and vault[1].t < bank[1].t) then
            table.remove(bank, 1)
        else
            table.remove(vault, 1)
        end
    end
end

-- The bank characters' log ------------------------------------------------------------------

local function ItemID(itemString)
    return tonumber(itemString:match("^item:(%d+)"))
end

-- items: { [item string] = count }, the item strings as Bank.ItemString
-- gives them. balance: the money we had before (nil: unknown). Returns the
-- money we have after.
local function Append(list, now, action, via, name, items, money, balance)
    local keys = {}
    for itemString, count in pairs(items or {}) do
        if type(itemString) == "string" and ItemID(itemString) and type(count) == "number" and count > 0 then
            keys[#keys + 1] = itemString
        end
    end
    table.sort(keys)
    for _, itemString in ipairs(keys) do
        list[#list + 1] = {
            t = now, a = action, v = via, w = name, i = ItemID(itemString),
            n = math.min(math.floor(items[itemString]), LIMITS.logCount), s = ns.Bank.Meaningful(itemString),
        }
    end
    if type(money) == "number" and money >= 1 then
        money = math.floor(money)
        if balance then
            balance = math.max(balance + (action == Log.IN and money or -money), 0)
        end
        list[#list + 1] = { t = now, a = action, v = via, w = name, m = money, r = balance }
    end
    return balance
end

-- As a bank character: writes down what we gave (given, moneyGiven) and got
-- (received, moneyReceived) from someone (name, as the log shows them), by
-- trade or mail (via: Log.TRADE, Log.MAIL, Log.COD, Log.RETURNED). Items
-- are { [item string] = count }, money is copper; before is the money we
-- had before (nil: unknown), so each money entry tells what was left.
function Log.Record(via, name, given, received, moneyGiven, moneyReceived, before)
    if not ns.playerGUID or not ns.Ranks.IsBank(ns.playerGUID) then
        return
    end
    local record = Data.GetOwnRecord(true)
    if not record or not Data.IsShareable(record) then
        return
    end
    local list = record.lg or {}
    local last = list[#list]
    local now = math.max(ns.Now(), last and last.t or 0)
    local count = #list
    name = Data.CleanName(name, LIMITS.text) or ""
    local balance = type(before) == "number" and before >= 0 and math.floor(before) or nil
    balance = Append(list, now, Log.IN, via, name, received, moneyReceived, balance)
    Append(list, now, Log.OUT, via, name, given, moneyGiven, balance)
    if #list == count then
        return
    end
    record.lg = list
    Log.Trim(record)
    Data.TouchOwn(record)
    ns.Debug("bank log: %d entries", #list - count)
end

-- The guild vault's log --------------------------------------------------------------------

-- How our copy of the vault's log was merged (lf in our record, see
-- Pack.lua): copies without it, or with a lower one, were merged by an
-- earlier version (2: a trial of 0.5.2 that still took a tab's purchase
-- for money out of the vault).
Log.FORMAT = 3

local function VaultKey(entry)
    return table.concat({ entry.y, entry.w, entry.i or 0, entry.s or "", entry.n or 0, entry.m or 0, entry.b or 0, entry.d or 0 }, "|")
end

local function Close(a, b, now)
    local slack = (now - math.min(a.t, b.t) > OLD) and SAME_OLD_ENTRY or SAME_ENTRY
    return math.abs(a.t - b.t) <= slack
end

-- The log an entry is in: the money's, or a tab's.
local function Stream(entry)
    return entry.i and (entry.b or 0) or "money"
end

-- Two reads of the same entry: alike in what the game tells of it, by the
-- same name, and close in time (the game gives its age to the hour). For
-- money, the same money left after it when both know it, which tells apart
-- entries otherwise alike (as many deposits of 1 copper), then whatever the
-- name (a character renamed shows under its new name); loosely, not
-- looking at it (a read made while the vault's money was not known yet
-- worked it out wrong).
local function Same(a, b, now, loose)
    if a.y ~= b.y or a.i ~= b.i or (a.s or "") ~= (b.s or "") or a.n ~= b.n or a.m ~= b.m or a.b ~= b.b or a.d ~= b.d then
        return false
    end
    local balances = a.m ~= nil and a.r ~= nil and b.r ~= nil
    if balances and a.r == b.r then
        return Close(a, b, now)
    end
    if a.w ~= b.w or (balances and not loose) then
        return false
    end
    return Close(a, b, now)
end

-- Where two copies of one of the vault's logs meet: the shift d (older's
-- entry i is newer's entry i + d) whose stretch in common is the longest,
-- entry by entry alike; nil when there is none. As both run to the end of
-- what someone read, a stretch in common runs to the end of one of them,
-- from the start of one of them. Loosely, the money left after money
-- entries may differ, but by the same all along (a read that saw the
-- vault's money wrong).
local function Align(older, newer, now, loose)
    local best, bestLength
    for d = 1 - #older, #newer - 1 do
        local first, last = math.max(1, 1 - d), math.min(#older, #newer - d)
        local length = last - first + 1
        if length > 0 and (not bestLength or length > bestLength) then
            local alike, shift = true, nil
            for i = last, first, -1 do
                local a, b = older[i], newer[i + d]
                if not Same(a, b, now, loose) then
                    alike = false
                    break
                end
                if a.m and a.r and b.r then
                    if shift == nil then
                        shift = b.r - a.r
                    elseif shift ~= b.r - a.r then
                        alike = false
                        break
                    end
                end
            end
            if alike then
                best, bestLength = d, length
            end
        end
    end
    return best
end

-- An entry both copies have: older's time (as first told), newer's name (a
-- character renamed) and money left (worked out later), unless unknown.
local function Shared(old, new)
    local copy = {}
    for field, value in pairs(old) do
        copy[field] = value
    end
    copy.w = new.w
    if new.r ~= nil then
        copy.r = new.r
    end
    return copy
end

-- Entries of one log, in its order, no earlier in time than the one before
-- them (times from two reads may be off by up to an hour).
local function InOrder(list)
    for index = 2, #list do
        if list[index].t < list[index - 1].t then
            local copy = {}
            for field, value in pairs(list[index]) do
                copy[field] = value
            end
            copy.t = list[index - 1].t
            list[index] = copy
        end
    end
    return list
end

local function ByTime(list)
    for index, entry in ipairs(list) do
        list[index] = { entry = entry, order = index }
    end
    table.sort(list, function(a, b)
        if a.entry.t ~= b.entry.t then
            return a.entry.t < b.entry.t
        end
        return a.order < b.order
    end)
    for index, item in ipairs(list) do
        list[index] = item.entry
    end
    return list
end

-- Where two copies do not meet entry by entry (copies merged by an earlier
-- version hold their entries in other orders): each entry of newer taken
-- for the closest one of older alike not taken yet, or added. By time.
local function Matched(older, newer, now)
    local result, taken = {}, {}
    for index, entry in ipairs(older) do
        result[index] = entry
    end
    for _, entry in ipairs(newer) do
        local best, bestGap
        for index, candidate in ipairs(older) do
            if not taken[index] and Same(candidate, entry, now) then
                local gap = math.abs(candidate.t - entry.t)
                if not best or gap < bestGap then
                    best, bestGap = index, gap
                end
            end
        end
        if best then
            taken[best] = true
            result[best] = Shared(older[best], entry)
        else
            result[#result + 1] = entry
        end
    end
    return ByTime(result)
end

-- Whether, outside where they meet (older's entries first to last, newer's
-- first + d to last + d), both still have an entry alike: copies in other
-- orders may meet by an entry at an end. (In a read, an entry alike one
-- the game no longer gave is a new one.)
local function AlikeLeft(older, newer, d, now)
    local first, last = math.max(1, 1 - d), math.min(#older, #newer - d)
    for i = 1, #older do
        if i < first or i > last then
            for j = 1, #newer do
                if (j < first + d or j > last + d) and Same(older[i], newer[j], now) then
                    return true
                end
            end
        end
    end
    return false
end

-- One of the vault's logs, oldest first: what was known (older) and a
-- later read of it, or a later member's copy (newer). Where they meet
-- (strictly, else loosely), their entries in common once, with what comes
-- before and after in either; where they do not, entry by entry. careful:
-- newer is a copy merged by an earlier version, whose entries may be in
-- another order; one that meets older by an entry at an end, with entries
-- alike left on both sides, goes entry by entry too.
local function MergeStream(older, newer, now, careful)
    if #newer == 0 then
        return older
    elseif #older == 0 then
        return newer
    end
    local d = Align(older, newer, now, false) or Align(older, newer, now, true)
    if not d or (careful and AlikeLeft(older, newer, d, now)) then
        return Matched(older, newer, now)
    end
    local result = {}
    local first, last = math.max(1, 1 - d), math.min(#older, #newer - d)
    for i = 1, first - 1 do
        result[#result + 1] = older[i]
    end
    for j = 1, first + d - 1 do
        result[#result + 1] = newer[j]
    end
    for i = first, last do
        result[#result + 1] = Shared(older[i], newer[i + d])
    end
    for i = last + 1, #older do
        result[#result + 1] = older[i]
    end
    for j = last + d + 1, #newer do
        result[#result + 1] = newer[j]
    end
    return InOrder(result)
end

-- The money entries that put money into the vault; the others take it out,
-- but a tab's purchase (buyTab): its price left the vault with the
-- withdrawal for it (withdrawForTab), the purchase is only told. (Taking
-- it out again made the money worked out before it a tab's price too high;
-- the guild's own log adds up only without.)
local VAULT_IN = { [Pack.VAULT_TYPES.deposit] = true, [Pack.VAULT_TYPES.depositSummary] = true, [Pack.VAULT_TYPES.refundRename] = true }
local BUY_TAB = Pack.VAULT_TYPES.buyTab

-- How much a money entry of the vault changes its money.
function Log.VaultDelta(entry)
    if VAULT_IN[entry.y] then
        return entry.m
    elseif entry.y == BUY_TAB then
        return 0
    end
    return -entry.m
end

-- The money log in the order its balances tell: an entry comes after the
-- one whose money left is its money before, the latest not after it (the
-- vault's money may come back to the same), else the earliest after it by
-- less than reads disagree on (they give times only to the hour, and
-- copies from different reads disagree on them; the balances do not).
-- Entries whose balance is unknown go by time. Then no entry earlier in
-- time than the one before it.
local function ChainOrder(list)
    local byAfter, before, after = {}, {}, {}
    for index, entry in ipairs(list) do
        if entry.r then
            byAfter[entry.r] = byAfter[entry.r] or {}
            table.insert(byAfter[entry.r], index)
            before[index] = entry.r - Log.VaultDelta(entry)
        end
    end
    local previous = {}
    local function Reaches(from, target)
        local steps = 0
        while from and steps <= #list do
            if from == target then
                return true
            end
            from, steps = previous[from], steps + 1
        end
        return false
    end
    for index, entry in ipairs(list) do
        if before[index] then
            local best, bestLate
            for _, candidate in ipairs(byAfter[before[index]] or {}) do
                local t = list[candidate].t
                local late = t > entry.t
                if candidate ~= index and not after[candidate] and not (late and t - entry.t > SAME_ENTRY)
                        and not Reaches(candidate, index) then
                    if not best or (bestLate and not late)
                            or (bestLate == late and (late and t < list[best].t or not late and t > list[best].t)) then
                        best, bestLate = candidate, late
                    end
                end
            end
            if best then
                previous[index], after[best] = best, index
            end
        end
    end
    -- Each chain from its first entry, the chains by when they start; then
    -- the entries of unknown balance, each after what is not later than it.
    local heads, unknown = {}, {}
    for index, entry in ipairs(list) do
        if not entry.r then
            unknown[#unknown + 1] = entry
        elseif not previous[index] then
            heads[#heads + 1] = index
        end
    end
    local ordered = {}
    for _, head in ipairs(heads) do
        local index = head
        while index do
            ordered[#ordered + 1] = list[index]
            index = after[index]
        end
    end
    for _, entry in ipairs(unknown) do
        local at = #ordered + 1
        while at > 1 and ordered[at - 1].t > entry.t do
            at = at - 1
        end
        table.insert(ordered, at, entry)
    end
    return InOrder(ordered)
end

-- Entries by log, each in its order.
local function Split(entries)
    local streams = {}
    for _, entry in ipairs(entries) do
        local key = Stream(entry)
        streams[key] = streams[key] or {}
        table.insert(streams[key], entry)
    end
    return streams
end

-- All logs' entries together, oldest first; at the same time, each log's in
-- its order.
local function Join(streams)
    local items = {}
    for key, list in pairs(streams) do
        for position, entry in ipairs(list) do
            items[#items + 1] = { entry = entry, key = tostring(key), position = position }
        end
    end
    table.sort(items, function(a, b)
        if a.entry.t ~= b.entry.t then
            return a.entry.t < b.entry.t
        elseif a.key ~= b.key then
            return a.key < b.key
        end
        return a.position < b.position
    end)
    for index, item in ipairs(items) do
        items[index] = item.entry
    end
    return items
end

-- base and more: vault entries, oldest first; more, a later read or a later
-- member's copy (careful: one merged by an earlier version). Returns them
-- merged, oldest first, each log on its own.
function Log.MergeVault(base, more, now, careful)
    local streams = Split(base)
    for key, list in pairs(Split(more)) do
        streams[key] = MergeStream(streams[key] or {}, list, now, careful)
    end
    if streams.money then
        streams.money = ChainOrder(streams.money)
    end
    return Join(streams)
end

-- A copy merged before Log.FORMAT, with the money left after the entries
-- before a tab's purchase as it was: reads then took the purchase for
-- money out of the vault, so what they worked out before it came out the
-- tab's price too high. Those entries are told by their chain, from the
-- purchase back: every one within a day of it whose money left is the
-- money before one of the chain as worked out then, wherever the copy
-- holds them (its order may be off); they get the price back, once. The
-- purchases: the guild's (a copy may have kept entries from before one,
-- and lost the purchase to its limit), else the copy's own. The entries
-- are copied, not changed.
function Log.RefundTabs(entries, purchases)
    local list, refunded = {}, {}
    for index, entry in ipairs(entries) do
        list[index] = entry
    end
    if not purchases then
        purchases = {}
        for _, entry in ipairs(entries) do
            if entry.y == BUY_TAB and entry.m and entry.r then
                purchases[#purchases + 1] = entry
            end
        end
    end
    for _, purchase in ipairs(purchases) do
        local values, chain, grown = { [purchase.r + purchase.m] = true }, {}, true
        while grown do
            grown = false
            for j, entry in ipairs(list) do
                if entry.y ~= BUY_TAB and not chain[j] and not refunded[j] and entry.m and entry.r and values[entry.r]
                        and math.abs(purchase.t - entry.t) <= DAY then
                    chain[j], grown = true, true
                    values[entry.r - Log.VaultDelta(entry)] = true
                end
            end
        end
        -- Once each: an entry given the price back may now have money left
        -- alike another's as worked out then.
        for j in pairs(chain) do
            local copy = {}
            for field, value in pairs(list[j]) do
                copy[field] = value
            end
            copy.r = math.max(copy.r - purchase.m, 0)
            list[j], refunded[j] = copy, true
        end
    end
    return list
end

-- A copy merged before Log.FORMAT, without the entries it holds twice or
-- more: of money entries alike with the same money left after them and
-- close in time, one (the vault's money tells them apart; so a renamed
-- character's too); of other entries alike and close in time, one, unless
-- they have the same time (one read gives all entries of an hour the same
-- time: those are as many entries; two reads, as many copies of one).
function Log.CleanCopy(entries, now, purchases)
    entries = Log.RefundTabs(entries, purchases)
    local kept, byKey = {}, {}
    for _, entry in ipairs(entries) do
        local byMoney = entry.m ~= nil and entry.r ~= nil
        local key = byMoney and ("$" .. entry.y .. "|" .. entry.m .. "|" .. entry.r) or VaultKey(entry)
        local twin = false
        for _, other in ipairs(byKey[key] or {}) do
            if Close(other, entry, now) and (byMoney or other.t ~= entry.t) then
                twin = true
                break
            end
        end
        if not twin then
            kept[#kept + 1] = entry
            byKey[key] = byKey[key] or {}
            table.insert(byKey[key], entry)
        end
    end
    return kept
end

-- The last merge of the members' copies, while they stay the same.
local lastMerge = {}

-- Every member's copy, merged: the vault's entries, oldest first, and the
-- names of its tabs as last read. The copies from the earliest read first;
-- those merged by an earlier version (no lf) cleaned first.
function Log.VaultEntries(guild)
    local copies = {}
    for guid, record in pairs(guild and guild.members or {}) do
        if record.gl and Data.IsShareable(record) and ns.Roster.IsKnownGUID(guid) then
            copies[#copies + 1] = { guid = guid, gl = record.gl, legacy = (record.lf or 0) < Log.FORMAT }
        end
    end
    table.sort(copies, function(a, b)
        if a.gl.t ~= b.gl.t then
            return a.gl.t < b.gl.t
        end
        return a.guid < b.guid
    end)
    local signature = {}
    for index, copy in ipairs(copies) do
        signature[index] = ("%s:%d:%d:%s"):format(tostring(copy.gl), #copy.gl.e, copy.gl.t, copy.legacy and "old" or "")
    end
    signature = table.concat(signature, ",")
    if lastMerge.signature ~= signature then
        local now, entries, purchases = ns.Now(), {}, {}
        for _, copy in ipairs(copies) do
            for _, entry in ipairs(copy.legacy and copy.gl.e or {}) do
                if entry.y == BUY_TAB and entry.m and entry.r then
                    purchases[#purchases + 1] = entry
                end
            end
        end
        for _, copy in ipairs(copies) do
            local list = copy.legacy and Log.CleanCopy(copy.gl.e, now, purchases) or copy.gl.e
            entries = Log.MergeVault(entries, list, now, copy.legacy)
        end
        lastMerge = { signature = signature, entries = entries, names = copies[#copies] and copies[#copies].gl.tn or {} }
    end
    return lastMerge.entries, lastMerge.names
end

local vaultTypes = Pack.VAULT_TYPES

-- The game asks for the vault's money log as the tab after its last.
local function MoneyTab()
    return (ns.Number(MAX_GUILDBANK_TABS) or LIMITS.tabs) + 1
end

-- How long ago the game says an entry is, in seconds: it gives years,
-- months, days and hours; half an hour is added, as it rounds down.
local function Age(years, months, days, hours)
    local function Count(value)
        value = ns.Number(value)
        return value and value > 0 and value or 0
    end
    return ((Count(years) * 365 + Count(months) * 30 + Count(days)) * 24 + Count(hours)) * HOUR + HOUR / 2
end

local function Name(name)
    return Data.CleanName(ns.Plain(name), LIMITS.text) or ""
end

-- The vault's tabs: { { name, viewable }... } (none until the game knows them).
local function VaultTabs()
    local tabs = {}
    local count = ns.Number(ns.Try(GetNumGuildBankTabs)) or 0
    for tab = 1, math.min(count, LIMITS.tabs) do
        local name, _, viewable = ns.Try(GetGuildBankTabInfo, tab)
        tabs[tab] = { name = Name(name), viewable = ns.Plain(viewable) == true }
    end
    return tabs
end

-- Asks the game for the vault's log: its money, and each tab we may see.
function Log.QueryVault()
    for tab, info in ipairs(VaultTabs()) do
        if info.viewable then
            ns.Try(QueryGuildBankLog, tab)
        end
    end
    ns.Try(QueryGuildBankLog, MoneyTab())
end

function Log.IsVaultIn(y)
    return VAULT_IN[y] == true
end

-- The vault's money after each of its money entries (the game's, oldest
-- first), worked out backwards from what it holds now (money). Left unknown
-- when it does not add up: the money not known yet, say.
local function Balances(entries, money)
    if not money or money < 0 then
        return
    end
    local after, balance = {}, money
    for index = #entries, 1, -1 do
        local entry = entries[index]
        after[index] = balance
        balance = balance - Log.VaultDelta(entry)
        if balance < 0 then
            return
        end
    end
    for index, entry in ipairs(entries) do
        entry.r = after[index]
    end
end

-- What the game told us of the vault's log, oldest first, and its tab names.
local function ReadVaultEntries(now)
    local entries = {}
    local tabs = VaultTabs()
    local names = {}
    for tab, info in ipairs(tabs) do
        names[tab] = info.name
        local count = info.viewable and ns.Number(ns.Try(GetNumGuildBankTransactions, tab)) or 0
        for index = 1, math.min(count, LIMITS.guildLog) do
            local kind, name, link, quantity, from, to, years, months, days, hours = ns.Try(GetGuildBankTransaction, tab, index)
            local y = vaultTypes[ns.Plain(kind)]
            local itemString = ns.Bank.ItemString(ns.Plain(link))
            quantity, from, to = ns.Number(quantity), ns.Number(from), ns.Number(to)
            local move = y == vaultTypes.move
            -- A move shows in the log of both its tabs: it is taken from
            -- the one it left, if we may see it.
            local keep
            if move then
                keep = tabs[from] and tabs[to] and (from == tab or not tabs[from].viewable)
            else
                keep = y == vaultTypes.deposit or y == vaultTypes.withdraw
            end
            if keep and itemString and quantity and quantity > 0 then
                entries[#entries + 1] = {
                    t = now - Age(years, months, days, hours), y = y, w = Name(name), i = ItemID(itemString),
                    n = math.min(math.floor(quantity), LIMITS.logCount), s = ns.Bank.Meaningful(itemString),
                    b = move and from or tab, d = move and to or nil,
                }
            end
        end
    end
    local count = ns.Number(ns.Try(GetNumGuildBankMoneyTransactions)) or 0
    local money, complete = {}, true
    for index = math.max(count - LIMITS.guildLog, 0) + 1, count do
        local kind, name, amount, years, months, days, hours = ns.Try(GetGuildBankMoneyTransaction, index)
        local y = vaultTypes[ns.Plain(kind)]
        amount = ns.Number(amount)
        if y and y ~= vaultTypes.move and amount and amount >= 0 then
            money[#money + 1] = { t = now - Age(years, months, days, hours), y = y, w = Name(name), m = math.floor(amount) }
            entries[#entries + 1] = money[#money]
        else
            complete = false
        end
    end
    if complete then
        Balances(money, ns.Number(ns.Try(GetGuildBankMoney)))
    end
    -- Oldest first, the game's order kept for entries of the same time.
    for index, entry in ipairs(entries) do
        entries[index] = { entry = entry, order = index }
    end
    table.sort(entries, function(a, b)
        if a.entry.t ~= b.entry.t then
            return a.entry.t < b.entry.t
        end
        return a.order < b.order
    end)
    for index, item in ipairs(entries) do
        entries[index] = item.entry
    end
    return entries, names
end

-- Reads the vault's log the game gave us into our record, merged with what
-- the guild knew of it.
function Log.ReadVault()
    local record = Data.GetOwnRecord(true)
    if not record or not Data.IsShareable(record) then
        return
    end
    local now = ns.Now()
    local entries, names = ReadVaultEntries(now)
    if #entries == 0 and #names == 0 then
        return
    end
    local known = Log.VaultEntries(Data.CurrentGuild(false))
    local merged = Log.MergeVault(known, entries, now)
    while #merged > LIMITS.guildLog do
        table.remove(merged, 1)
    end
    local old = record.gl
    if old and ns.Same(old.e, merged) and ns.Same(old.tn, names) and record.lf == Log.FORMAT then
        return
    end
    record.gl = { t = now, tn = names, e = merged }
    record.lf = Log.FORMAT
    Log.Trim(record)
    Data.TouchOwn(record)
    ns.Debug("guild vault log: %d entries read, %d kept", #entries, #record.gl.e)
end

-- Two names alike, either maybe with a realm.
local function Bare(name)
    return (name:match("^([^%-]+)") or name):lower()
end

local function SameName(a, b)
    return type(a) == "string" and type(b) == "string" and Bare(a) == Bare(b)
end

-- Pairs the candidates ({ a, b, gap, order }), the closest in time first;
-- a line already paired takes no other.
local function Pair(candidates)
    table.sort(candidates, function(x, y)
        if x.gap ~= y.gap then
            return x.gap < y.gap
        end
        return x.order < y.order
    end)
    for _, pair in ipairs(candidates) do
        if not pair.a.pair and not pair.b.pair then
            pair.a.pair, pair.b.pair = pair.b, pair.a
        end
    end
end

-- Money one bank character gave another (givers, their trades and mail
-- out) and the other took (takers): the same money, by the same way, each
-- naming the other; a trade at once, a mail taken after it was sent.
local function BetweenBanks(givers, takers)
    local byMoney = {}
    for _, taker in ipairs(takers) do
        local m = taker.line.entry.m
        byMoney[m] = byMoney[m] or {}
        table.insert(byMoney[m], taker)
    end
    local candidates = {}
    for _, giver in ipairs(givers) do
        local given = giver.line.entry
        for _, taker in ipairs(byMoney[given.m] or {}) do
            local taken = taker.line.entry
            local gap = taken.t - given.t
            local within
            if given.v == Log.TRADE then
                within = math.abs(gap) <= TRADE_GAP
            else
                within = gap >= -TRADE_GAP and gap <= MAIL_LIFE
            end
            if within and taken.v == given.v and taker.line.bank ~= giver.line.bank and SameName(given.w, taker.name)
                    and SameName(taken.w, giver.name) then
                candidates[#candidates + 1] = { a = giver.line, b = taker.line, gap = math.abs(gap), order = #candidates }
            end
        end
    end
    Pair(candidates)
end

-- What the Log subtab shows: every entry, newest first, as { source =
-- "bank" (bank = its bank character's GUID, record = its record) or
-- "vault" (tabs = the vault's tab names), entry, at = its time }.
-- A bank character's money put into the vault or taken from it, and the
-- vault's entry for it, are paired: each line has the other as pair, and
-- the vault's takes the bank character's time, which is exact. So are the
-- giver's and the taker's entries of money one bank character gave another
-- (see BetweenBanks).
function Log.Lines(guild)
    local lines, atVault, givers, takers = {}, {}, {}, {}
    for guid, record in pairs(guild and guild.members or {}) do
        if record.lg and Data.IsShareable(record) and ns.Roster.IsKnownGUID(guid) then
            local name = Data.NameOf(guid, record)
            for _, entry in ipairs(record.lg) do
                local line = { source = "bank", bank = guid, record = record, entry = entry, at = entry.t, order = #lines }
                lines[#lines + 1] = line
                if entry.v == Log.VAULT and entry.m then
                    atVault[#atVault + 1] = { line = line, name = name }
                elseif (entry.v == Log.TRADE or entry.v == Log.MAIL) and entry.m then
                    local list = entry.a == Log.OUT and givers or takers
                    list[#list + 1] = { line = line, name = name }
                end
            end
        end
    end
    BetweenBanks(givers, takers)
    local types = Pack.VAULT_TYPES
    local vault, tabs = Log.VaultEntries(guild)
    -- Every vault entry a bank character's could be, then the closest in
    -- time first: the bank character's time is exact, the vault's is off by
    -- half an hour at most.
    local candidates = {}
    for _, entry in ipairs(vault) do
        local line = { source = "vault", tabs = tabs, entry = entry, at = entry.t, order = #lines }
        lines[#lines + 1] = line
        local taken = entry.y == types.withdraw
        if entry.m and (taken or entry.y == types.deposit) then
            for _, own in ipairs(atVault) do
                local mine = own.line.entry
                local gap = math.abs(mine.t - entry.t)
                if mine.m == entry.m and mine.a == (taken and Log.IN or Log.OUT) and SameName(entry.w, own.name)
                        and gap <= PAIR_GAP then
                    candidates[#candidates + 1] = { a = line, b = own.line, gap = gap, order = #candidates }
                end
            end
        end
    end
    Pair(candidates)
    for _, line in ipairs(lines) do
        if line.source == "vault" and line.pair then
            line.at = line.pair.entry.t
        end
    end
    table.sort(lines, function(a, b)
        if a.at ~= b.at then
            return a.at > b.at
        end
        if a.source ~= b.source then
            return a.source < b.source
        end
        if a.bank ~= b.bank then
            return (a.bank or "") < (b.bank or "")
        end
        -- At the same time, the later written first, as each log is
        -- written oldest first: a mail's postage above its money.
        return a.order > b.order
    end)
    return lines
end

function Log.Init()
    local vaultOpen = false
    local frame = CreateFrame("Frame")
    ns.RegisterEvents(frame, "GUILDBANKLOG_UPDATE", "GUILDBANK_UPDATE_MONEY")
    frame:SetScript("OnEvent", function(_, event)
        if event == "GUILDBANKLOG_UPDATE" then
            ns.Debounce("GuildVaultLog", READ_DELAY, Log.ReadVault)
        elseif vaultOpen then
            -- The vault's money changed while we are at it: its money log
            -- has a new entry, which the game only gives when asked.
            ns.Debounce("GuildVaultMoney", READ_DELAY, function()
                ns.Try(QueryGuildBankLog, MoneyTab())
            end)
        end
    end)
    ns.On("GuildBankOpened", function()
        vaultOpen = true
        C_Timer.After(QUERY_DELAY, Log.QueryVault)
    end)
    ns.On("GuildBankClosed", function()
        vaultOpen = false
    end)
end
