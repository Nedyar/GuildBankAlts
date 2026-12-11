-- The bank's log (Log.lua, the log part of Deliveries.lua, LogView.lua):
-- what bank characters trade and mail, and the guild vault's own log.
local H = ...

local function Errors(world, label)
    H.eq(#world.errors, 0, "no errors: " .. label)
    for _, err in ipairs(world.errors) do
        print("   " .. err)
    end
    world.errors = {}
end

local function Find(list, fn)
    for _, item in ipairs(list or {}) do
        if fn(item) then
            return item
        end
    end
end

local function FindLast(list, fn)
    for index = #(list or {}), 1, -1 do
        if fn(list[index]) then
            return list[index]
        end
    end
end

local function Count(list, fn)
    local count = 0
    for _, item in ipairs(list or {}) do
        if fn(item) then
            count = count + 1
        end
    end
    return count
end

local CLOTH, ORE, HERB, SWORD = 2589, 2771, 8545, 12345
local HOUR = 3600

local world = H.NewWorld({ seed = 21, senderFormat = "short", strictWhispers = true, communities = H.FakeCommunities })
local bank = world:NewClient("Bank Holder", { rank = "Banco", rankIndex = 4, money = 100000 })
local second = world:NewClient("Second Bank", { rank = "Banco", rankIndex = 4 })
local alice = world:NewClient("Alice Smith", { rank = "Miembro", rankIndex = 3, money = 50000 })
local olga = world:NewClient("Olga Price", { rank = "Oficial", rankIndex = 1 })
for _, client in ipairs({ bank, second, alice, olga }) do
    world:Login(client)
end
world:RunFor(60)
Errors(world, "login")

local ns = bank.ns
local Log = ns.Log

local function Record(client, of)
    return client.ns.Data.GetGuild("Test Guild").members[of.guid]
end

local function LogOf(client, of)
    local record = Record(client, of)
    return record and record.lg or {}
end

-- The entries of a bank log alike the one given (fields left out match any).
local function Entries(log, want)
    local found = {}
    for _, entry in ipairs(log) do
        local same = true
        for key, value in pairs(want) do
            if entry[key] ~= value then
                same = false
            end
        end
        if same then
            found[#found + 1] = entry
        end
    end
    return found
end

local function Has(log, want)
    return #Entries(log, want) == 1
end

H.section("Log: trades")
world:Trade(bank, alice, { [1] = { ORE, 5 } }, { [1] = { CLOTH, 10 }, [2] = { HERB, 3 } }, { bMoney = 1500 })
world:RunFor(2)
local log = LogOf(bank, bank)
H.eq(#log, 4, "a trade: what came in and what went out, one entry each")
H.check(Has(log, { a = Log.IN, v = Log.TRADE, w = "Alice Smith", i = CLOTH, n = 10 }), "the items received, with whom")
H.check(Has(log, { a = Log.IN, v = Log.TRADE, i = HERB, n = 3 }), "each kind of item")
H.check(Has(log, { a = Log.IN, v = Log.TRADE, m = 1500 }), "the money received")
H.check(Has(log, { m = 1500, r = 100000 + 1500 }), "with the money the bank character had left after it")
H.check(Has(log, { a = Log.OUT, v = Log.TRADE, w = "Alice Smith", i = ORE, n = 5 }), "the items given")
H.check(log[1].t == log[4].t and log[1].t <= Record(bank, bank).t, "all at the trade's time")
H.eq(Record(alice, alice).lg, nil, "a member who is not a bank character writes nothing down")
world:Trade(alice, olga, { [1] = { CLOTH, 1 } }, {}, { bMoney = 10 })
world:RunFor(2)
H.eq(Record(alice, alice).lg, nil, "not even trading among themselves")
world:Trade(bank, alice, { [1] = { ORE, 1 } }, {}, { cancel = true })
world:RunFor(2)
H.eq(#LogOf(bank, bank), 4, "a cancelled trade is not written down")
world:RunFor(120)
H.eq(#LogOf(olga, bank), 4, "the guild gets the bank character's log")
Errors(world, "trades")

H.section("Log: mail")
world:Mail(bank, "Alice Smith", { [1] = { CLOTH, 5 } }, { cod = 30 })
world:Mail(bank, "alice smith", {}, { money = 2000 })
world:RunFor(2)
log = LogOf(bank, bank)
H.check(Has(log, { a = Log.OUT, v = Log.MAIL, w = "Alice Smith", i = CLOTH, n = 5 }), "items sent by mail")
H.check(Has(log, { a = Log.OUT, v = Log.MAIL, w = "Alice Smith", m = 2000, r = bank.money - 2000 }),
    "money sent, to the guildmate however typed, and what was left")
H.eq(#Entries(log, { a = Log.OUT, v = Log.POSTAGE, w = "Alice Smith", m = 30 }), 2, "the postage of each mail, to whom")
H.check(Has(log, { v = Log.POSTAGE, r = bank.money - 2000 - 30 }), "and what was left after it")
world:Mail(bank, "Nobody Here", { [1] = { ORE, 1 } }, { fail = true })
world:RunFor(2)
H.eq(#LogOf(bank, bank), 8, "mail the game refuses to send is not written down")
world:Mail(bank, "Olga Price", { [1] = { CLOTH, 1 }, [2] = { CLOTH, 1 }, [3] = { ORE, 1 } })
world:RunFor(2)
H.check(Has(LogOf(bank, bank), { v = Log.POSTAGE, w = "Olga Price", m = 90 }), "postage per item attached")

-- Alice sends items and money; the bank character takes them.
world:Mail(alice, "Bank Holder", { [1] = { HERB, 4 }, [2] = { ORE, 2 } }, { money = 700 })
local had = bank.money
world:TakeMail(bank, 1)
log = LogOf(bank, bank)
H.check(Has(log, { a = Log.IN, v = Log.MAIL, w = "Alice Smith", i = HERB, n = 4 })
    and Has(log, { a = Log.IN, v = Log.MAIL, i = ORE, n = 2 }), "items taken from the mailbox")
H.check(Has(log, { a = Log.IN, v = Log.MAIL, w = "Alice Smith", m = 700, r = had + 700 }), "and the money, and what was left")
H.eq(bank.money, had + 700, "(as the game has it)")
-- Bags full: the game refuses the items.
world:Mail(alice, "Bank Holder", { [1] = { HERB, 9 } })
bank.bagsFull = true
world:TakeMail(bank, 1)
H.eq(#Entries(LogOf(bank, bank), { i = HERB, n = 9 }), 0, "items the game refuses are not written down")
bank.bagsFull = false
world:TakeMail(bank, 1, 1)
H.eq(#Entries(LogOf(bank, bank), { i = HERB, n = 9 }), 1, "until they are taken")
-- Cash on delivery: taking the item pays it.
world:Mail(alice, "Bank Holder", { [1] = { SWORD, 1 } }, { cod = 5000 })
had = bank.money
world:TakeMail(bank, 1, 1)
log = LogOf(bank, bank)
H.check(Has(log, { a = Log.IN, v = Log.MAIL, i = SWORD, n = 1 }), "an item sent cash on delivery")
H.check(Has(log, { a = Log.OUT, v = Log.COD, w = "Alice Smith", m = 5000, r = had - 5000 }), "and the cash on delivery paid for it")
-- Mail coming back, and mail from the auction house.
bank.inbox[#bank.inbox + 1] = { from = "Alice Smith", items = { { CLOTH, 6 } }, returned = true }
bank.inbox[#bank.inbox + 1] = { from = "Auction House", items = {}, money = 12345 }
world:TakeMail(bank, 1)
had = bank.money
world:TakeMail(bank, 1, "money")
log = LogOf(bank, bank)
H.check(Has(log, { a = Log.IN, v = Log.RETURNED, w = "Alice Smith", i = CLOTH, n = 6 }), "a mail that came back")
H.check(Has(log, { a = Log.IN, v = Log.MAIL, w = "Auction House", m = 12345, r = had + 12345 }),
    "the auction house's mail, by the name it gives")
-- Mail between bank characters: each writes down its side.
world:Mail(bank, "Second Bank", { [1] = { ORE, 7 } })
world:TakeMail(second, 1)
H.check(Has(LogOf(bank, bank), { a = Log.OUT, w = "Second Bank", i = ORE, n = 7 })
    and Has(LogOf(second, second), { a = Log.IN, w = "Bank Holder", i = ORE, n = 7 }), "between bank characters, both sides")
-- A member who is not a bank character takes mail: nothing.
world:Mail(bank, "Olga Price", { [1] = { HERB, 1 } })
world:TakeMail(olga, 1)
H.eq(Record(olga, olga).lg, nil, "a member taking mail writes nothing down")
Errors(world, "mail")

H.section("Log: the guild vault")
world:VaultTab("Main")
world:VaultTab("Officers", false)
world:VaultMoney("deposit", "Alice Smith", 10000)
world:VaultItem(1, "deposit", "Alice Smith", CLOTH, 20)
world:VaultItem(2, "withdraw", "Olga Price", SWORD, 1)
world.base = world.base + 5 * HOUR
world:VaultMoney("repair", "Olga Price", 250)
world.base = world.base + 2 * HOUR
olga.ns.Data.GetOwnRecord(true)
world:OpenGuildBank(olga, 9750)
world:RunFor(10)
world:CloseGuildBank(olga)
local vault = Record(olga, olga).gl
H.check(vault ~= nil and #vault.e == 3, "a member at the vault reads its log: its money and the tabs it may see")
H.check(vault and vault.tn[1] == "Main" and vault.tn[2] == "Officers", "with the tabs' names")
local types = ns.Pack.VAULT_TYPES
local deposit = vault and Find(vault.e, function(e) return e.m == 10000 end)
local now = world:ServerTime()
H.check(deposit and deposit.y == types.deposit and deposit.w == "Alice Smith"
    and math.abs((now - 7 * HOUR) - deposit.t) <= HOUR, "a deposit, with who and about when")
local repair = vault and Find(vault.e, function(e) return e.y == types.repair end)
H.check(repair and repair.m == 250 and math.abs((now - 2 * HOUR) - repair.t) <= HOUR, "repairs")
H.check(deposit and deposit.r == 10000 and repair and repair.r == 9750,
    "the vault's money after each, worked out back from what it holds")
local cloth = vault and Find(vault.e, function(e) return e.i == CLOTH end)
H.check(cloth and cloth.n == 20 and cloth.b == 1 and cloth.y == types.deposit, "items, with their tab")
H.eq(vault and Find(vault.e, function(e) return e.i == SWORD end), nil, "not the tabs the member may not see")
world:RunFor(120)
local lines = alice.ns.Log.Lines(alice.ns.Data.CurrentGuild(false))
H.eq(Count(lines, function(line) return line.source == "vault" end), 3, "the guild gets it")

-- Later, another member reads it again, with one more entry: the same
-- entries are not told twice, though the game gives their age to the hour.
world.base = world.base + 3 * HOUR + 1700
world:VaultMoney("withdraw", "Bank Holder", 5000)
world:OpenGuildBank(alice, 4750)
world:RunFor(10)
H.eq(#Record(alice, alice).gl.e, 4, "a second read adds only what is new")
world:RunFor(120)
local entries = olga.ns.Log.VaultEntries(olga.ns.Data.CurrentGuild(false))
H.eq(#entries, 4, "and the guild has each entry once")
-- More than the game keeps (its last 25 money entries): what the guild read
-- before stays. The 5 entries nobody read in time are lost.
for i = 1, 30 do
    world:VaultMoney("deposit", "Mike Stone", i)
end
world.base = world.base + HOUR
world:OpenGuildBank(olga, 5000)
world:RunFor(10)
vault = Record(olga, olga).gl
H.eq(#vault.e, 4 + 25, "the log reaches further back than the game's")
H.check(Find(vault.e, function(e) return e.m == 10000 end) and not Find(vault.e, function(e) return e.m == 5 end),
    "with the older entries the guild read before")
-- A move between tabs is in the log of both: it is told once.
world:VaultTab("Third")
world:VaultItem(1, "move", "Olga Price", ORE, 3, 3)
local moved = world.vault.tabs[1].log[#world.vault.tabs[1].log]
table.insert(world.vault.tabs[3].log, { kind = "move", name = "Olga Price", itemID = ORE, count = 3, tab1 = 1, tab2 = 3, at = moved.at })
world:OpenGuildBank(olga, 5000)
world:RunFor(10)
vault = Record(olga, olga).gl
H.eq(Count(vault.e, function(e) return e.y == types.move end), 1, "a move between tabs, once")
local move = Find(vault.e, function(e) return e.y == types.move end)
H.check(move and move.b == 1 and move.d == 3 and move.n == 3, "from one tab to the other")
-- Nothing new: our record is not stamped again.
local stamped = Record(olga, olga).t
world:OpenGuildBank(olga, 5000)
world:RunFor(10)
H.eq(Record(olga, olga).t, stamped, "reading the same log again changes nothing")
-- The vault's money not known yet (it does not add up): no money left made up.
world:VaultMoney("deposit", "Alice Smith", 777)
world:OpenGuildBank(olga, 0)
world:RunFor(10)
local unknown = Find(Record(olga, olga).gl.e, function(e) return e.m == 777 end)
H.check(unknown and unknown.r == nil, "when the vault's money does not add up, what was left stays unknown")
H.check(Find(Record(olga, olga).gl.e, function(e) return e.m == 250 end).r == 9750, "what was known stays")
world:RunFor(150)
Errors(world, "vault")

H.section("Log: merging reads of the vault")
local base = world:ServerTime()
local function V(t, y, w, m)
    return { t = base - t, y = y, w = w, m = m }
end
local merged = Log.MergeVault({ V(10 * HOUR, 1, "A", 5), V(9 * HOUR, 1, "A", 5) }, { V(10 * HOUR - 1800, 1, "A", 5),
    V(9 * HOUR + 1800, 1, "A", 5), V(HOUR, 1, "A", 5) }, base)
H.eq(#merged, 3, "alike entries close in time are the same, each once; a new one is added")
merged = Log.MergeVault({ V(10 * HOUR, 1, "A", 5) }, { V(5 * HOUR, 1, "A", 5) }, base)
H.eq(#merged, 2, "alike entries far apart are two")
merged = Log.MergeVault({ V(10 * HOUR, 1, "A", 5) }, { V(10 * HOUR, 2, "A", 5), V(10 * HOUR, 1, "B", 5), V(10 * HOUR, 1, "A", 6) }, base)
H.eq(#merged, 4, "entries that differ in anything are different")
merged = Log.MergeVault({ V(60 * 86400, 1, "A", 5) }, { V(62 * 86400, 1, "A", 5) }, base)
H.eq(#merged, 1, "old entries, whose age the game gives in months, may be further apart")
merged = Log.MergeVault({ V(3 * HOUR, 1, "A", 5) }, { V(9 * HOUR, 1, "B", 1) }, base)
H.check(merged[1].w == "B" and merged[2].w == "A", "oldest first")
local known = V(3 * HOUR, 1, "A", 5)
local read = V(3 * HOUR, 1, "A", 5)
read.r = 800
merged = Log.MergeVault({ known }, { read }, base)
H.check(#merged == 1 and merged[1].r == 800 and known.r == nil, "the money left, when only the new read knows it")
-- A fresh read: the last entries of each of the game's logs. An entry alike
-- one older than the oldest it gave is new, though close in time.
local older = V(2 * HOUR, 2, "A", 5)
local window = { V(2 * HOUR - 60, 1, "B", 1), V(HOUR + 1200, 2, "A", 5) }
merged = Log.MergeVault({ older, V(2 * HOUR - 60, 1, "B", 1) }, window, base)
H.eq(#merged, 3, "a fresh read: what is older than what the game gave is not taken for a new entry")
merged = Log.MergeVault({ V(2 * HOUR - 60, 1, "B", 1), V(HOUR + 1000, 2, "A", 5) }, window, base)
H.eq(#merged, 2, "the same entries read again are still the same")
-- The money log in the order its balances tell, whatever the times reads
-- gave (they disagree by up to an hour).
local function M(r, t)
    local entry = V(t, 1, "A", 1)
    entry.r = r
    return entry
end
merged = Log.MergeVault({}, { M(3, HOUR - 600), M(1, HOUR - 610), M(2, HOUR - 500), M(5, HOUR - 550), M(4, HOUR - 605) }, base)
local balances = {}
for index, entry in ipairs(merged) do
    balances[index] = entry.r
end
H.eq(table.concat(balances, ","), "1,2,3,4,5", "money entries in the order their balances tell")
local ordered = true
for index = 2, #merged do
    ordered = ordered and merged[index].t >= merged[index - 1].t
end
H.check(ordered, "with times that do not go back")
-- The vault's money back to what it was: each entry after the latest one
-- before it that left what it had.
local function Money(y, m, r, t)
    local entry = V(t, y, "A", m)
    entry.r = r
    return entry
end
merged = Log.MergeVault({}, { Money(2, 5000, 10000, 20 * HOUR), Money(1, 30, 10030, 3 * HOUR), Money(2, 30, 10000, 2 * HOUR) }, base)
H.check(merged[1].m == 5000 and merged[2].m == 30 and merged[2].y == 1 and merged[3].y == 2 and merged[3].m == 30,
    "money going back to what it was: still in order")

H.section("Log: many alike entries, and a renamed character")
local spam = H.NewWorld({ seed = 61, senderFormat = "short", strictWhispers = true })
local first = spam:NewClient("First Reader", { rank = "Miembro", rankIndex = 3 })
local later = spam:NewClient("Later Reader", { rank = "Miembro", rankIndex = 3 })
spam:Login(first)
spam:Login(later)
spam:RunFor(60)
spam:VaultTab("Main")
local function Visit(world2, client, money)
    world2:OpenGuildBank(client, money)
    world2:RunFor(10)
    world2:CloseGuildBank(client)
    world2:RunFor(150)
end
local function MoneyEntries(client)
    local list = {}
    for _, entry in ipairs(client.ns.Log.VaultEntries(client.ns.Data.CurrentGuild(false))) do
        if entry.m then
            list[#list + 1] = entry
        end
    end
    return list
end
-- Deposits of 1 copper, more between two reads than the game keeps.
for _ = 1, 10 do
    spam:VaultMoney("deposit", "Penny Giver", 1)
end
Visit(spam, first, 10)
for _ = 1, 20 do
    spam:VaultMoney("deposit", "Penny Giver", 1)
end
spam.base = spam.base + 1800
Visit(spam, later, 30)
local pennies = MoneyEntries(first)
H.eq(#pennies, 30, "30 deposits alike, read 10 then the last 25: each once")
local chained = true
for index, entry in ipairs(pennies) do
    chained = chained and entry.r == index
end
H.check(chained, "in order, each with the money left after it")
-- The character renamed: the game shows its new name in the whole log.
for _, entry in ipairs(spam.vault.money) do
    entry.name = "Penny Saver"
end
spam:VaultMoney("deposit", "Penny Saver", 1)
spam:VaultMoney("deposit", "Penny Saver", 1)
spam.base = spam.base + 1800
Visit(spam, first, 32)
pennies = MoneyEntries(later)
H.eq(#pennies, 32, "a renamed character's entries are not told again")
H.eq(Count(pennies, function(e) return e.w == "Penny Saver" end), 25, "those read again under the new name")
-- Items alike: several in one read are as many entries; read again, the same.
spam:VaultItem(1, "deposit", "Cloth Giver", CLOTH, 20)
spam:VaultItem(1, "deposit", "Cloth Giver", CLOTH, 20)
spam:VaultItem(1, "deposit", "Cloth Giver", CLOTH, 20)
Visit(spam, first, 32)
local function ClothEntries(client)
    return Count(client.ns.Log.VaultEntries(client.ns.Data.CurrentGuild(false)), function(e) return e.i == CLOTH end)
end
H.eq(ClothEntries(later), 3, "three stacks alike, put in at once: three entries")
spam.base = spam.base + 1800
spam:VaultItem(1, "deposit", "Cloth Giver", CLOTH, 20)
Visit(spam, later, 32)
H.eq(ClothEntries(first), 4, "one more later: four, not seven")
-- A tab bought with the vault's money: its price leaves with the withdrawal
-- for it; the purchase itself takes nothing more out.
spam:VaultMoney("deposit", "Guild Master", 1000000)
spam:VaultMoney("withdrawForTab", "Guild Master", 1000000)
spam:VaultMoney("buyTab", "Guild Master", 1000000)
spam.base = spam.base + 1800
Visit(spam, later, 32)
local types2 = later.ns.Pack.VAULT_TYPES
local function Last(client, y)
    local found
    for _, entry in ipairs(client.ns.Log.VaultEntries(client.ns.Data.CurrentGuild(false))) do
        if entry.y == y then
            found = entry
        end
    end
    return found
end
H.check(Last(first, types2.buyTab).r == 32 and Last(first, types2.withdrawForTab).r == 32
    and Last(first, types2.deposit).r == 1000032, "a tab's purchase: the money left before it as it is")
local purchaseLine = { source = "vault", entry = Last(first, types2.buyTab) }
local before, after = first.ns.LogView.Balance(purchaseLine)
H.check(before == 32 and after == 32, "its line: the same before and after")
Errors(spam, "alike entries")

H.section("Log: copies merged by an earlier version")
-- Before 0.5.2, a read was merged entry by entry: its copy may hold entries
-- twice (same money left; or alike, read at other times). Read, they go.
local now2 = ns.Now()
local function E(t, y, w, fields)
    local entry = { t = now2 - t, y = y, w = w }
    for field, value in pairs(fields) do
        entry[field] = value
    end
    return entry
end
local copyA = {
    E(5 * HOUR, 1, "Penny", { m = 1, r = 1 }),
    E(5 * HOUR - 50, 1, "Penny", { m = 1, r = 1 }),
    E(4 * HOUR, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
    E(4 * HOUR, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
    E(3 * HOUR, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
    E(3 * HOUR, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
}
local copyB = {
    E(5 * HOUR - 1800, 1, "Penny Saver", { m = 1, r = 1 }),
    E(4 * HOUR - 1800, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
    E(4 * HOUR - 1800, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
    E(HOUR, 2, "Penny Saver", { m = 1, r = 0 }),
}
local function Guild(formatA, formatB)
    return { members = {
        [alice.guid] = { t = now2, n = "Alice Smith", lf = formatA, gl = { t = now2 - 2 * HOUR, tn = {}, e = copyA } },
        [olga.guid] = { t = now2, n = "Olga Price", lf = formatB, gl = { t = now2 - 60, tn = {}, e = copyB } },
    } }
end
entries = Log.VaultEntries(Guild(nil, nil))
H.eq(Count(entries, function(e) return e.m == 1 and e.y == 1 end), 1, "a money entry twice in a copy, and in another under a new name: once")
H.eq(Count(entries, function(e) return e.i == CLOTH end), 2, "two stacks put in at once (read twice, at other times): two")
H.eq(#entries, 4, "and the entry the later copy adds")
-- Two such copies with the same entries in other orders (each took their
-- times from other reads): each once, though they meet by an entry at an
-- end.
entries = Log.VaultEntries({ members = {
    [alice.guid] = { t = now2, n = "Alice Smith", gl = { t = now2 - 2 * HOUR, tn = {}, e = {
        E(4 * HOUR, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
        E(4 * HOUR - 300, 1, "Ore Giver", { i = ORE, n = 5, b = 1 }),
    } } },
    [olga.guid] = { t = now2, n = "Olga Price", gl = { t = now2 - 60, tn = {}, e = {
        E(4 * HOUR - 600, 1, "Ore Giver", { i = ORE, n = 5, b = 1 }),
        E(4 * HOUR - 900, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
    } } },
} })
H.eq(#entries, 2, "copies in other orders: each entry once")
-- Before 0.5.2, reads took a tab's purchase for money out of the vault: the
-- money left they worked out before it came out the tab's price too high.
-- Such copies get it back, also one that lost the purchase to its limit.
local PRICE = 1000000
local types3 = ns.Pack.VAULT_TYPES
local inflated = {
    E(3 * HOUR, types3.deposit, "Penny", { m = 1, r = 800025 }),
    E(2 * HOUR, types3.deposit, "Penny", { m = 1, r = 800025 + PRICE }),
    E(2 * HOUR, types3.withdraw, "Master", { m = 800000, r = 25 + PRICE }),
    E(2 * HOUR, types3.deposit, "Master", { m = PRICE, r = 25 + 2 * PRICE }),
    E(2 * HOUR, types3.withdrawForTab, "Master", { m = PRICE, r = 25 + PRICE }),
    E(2 * HOUR, types3.buyTab, "Master", { m = PRICE, r = 25 }),
    -- The same purchase again, as such copies held it.
    E(2 * HOUR, types3.withdraw, "Master", { m = 800000, r = 25 + PRICE }),
    E(2 * HOUR, types3.deposit, "Master", { m = PRICE, r = 25 + 2 * PRICE }),
    E(2 * HOUR, types3.withdrawForTab, "Master", { m = PRICE, r = 25 + PRICE }),
    E(2 * HOUR, types3.buyTab, "Master", { m = PRICE, r = 25 }),
}
local orphan = { E(2 * HOUR - 600, types3.withdrawForTab, "Master", { m = PRICE, r = 25 + PRICE }) }
entries = Log.VaultEntries({ members = {
    [alice.guid] = { t = now2, n = "Alice Smith", gl = { t = now2 - HOUR, tn = {}, e = inflated } },
    [olga.guid] = { t = now2, n = "Olga Price", gl = { t = now2 - 60, tn = {}, e = orphan } },
} })
local lefts = {}
for index, entry in ipairs(entries) do
    lefts[index] = entry.r
end
H.eq(table.concat(lefts, ","), "800025,25,1000025,25,25",
    "a tab's purchase in a copy merged before: the money left before it given back, each entry once")
-- A copy merged by this version is not cleaned: alike entries read at other
-- times are as many entries.
entries = Log.VaultEntries({ members = { [alice.guid] = { t = now2, n = "Alice Smith", lf = Log.FORMAT, gl = { t = now2 - 60, tn = {}, e = {
    E(3 * HOUR, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
    E(2 * HOUR, 1, "Cloth Giver", { i = CLOTH, n = 20, b = 1 }),
} } } } })
H.eq(#entries, 2, "a copy merged by this version is taken as it is")

H.section("Log: the Log subtab")
local env = alice.env
env.GuildBankAltsGuildTab._scripts.OnClick(env.GuildBankAltsGuildTab)
local page = env.GuildBankAltsGuildPanel
H.eq(page.SubTabs.Tabs[3]:GetText(), "Log", "a third subtab")
page.SubTabs.Tabs[3]._scripts.OnClick(page.SubTabs.Tabs[3])
H.check(page.Log:IsShown() and not page.Requests:IsShown() and not page.Bank:IsShown(), "the log shows")
H.check(page.LogFilters[1]:IsShown() and not page.OnlyOpen:IsShown() and not page.Hint:IsShown(), "with its filters only")
local elements = page.Log.ScrollBox._provider.elements
local all = #elements
H.check(all > 20, "every entry is listed")
H.check(elements[1].line.entry.t >= elements[all].line.entry.t, "newest first")
local function TextOf(element)
    local row = H.NewObject(alice, "Frame")
    page.Log.ScrollBox._view.init(row, element)
    return row.Text:GetText(), row
end
local tradeLine = Find(elements, function(e)
    return e.line.source == "bank" and e.line.entry.v == Log.TRADE and e.line.entry.i == CLOTH
end)
local text, row = TextOf(tradeLine)
H.check(text:find("[Bank Holder]", 1, true) and text:find("Alice Smith", 1, true) and text:find("deposited", 1, true)
    and text:find(" x 10", 1, true) and text:find("(by trade)", 1, true) and text:find("ago )", 1, true), "a bank character's line: " .. text)
row._scripts.OnEnter(row)
H.check(env.GameTooltip:IsShown(), "it has a tooltip")
local tip = env.GameTooltip._lines
H.check(tip[#tip]:find("^%d%d/%d%d/%d%d%d%d %d%d:%d%d$") ~= nil, "telling when: " .. tostring(tip[#tip]))
-- An item's line: the item's tooltip, then when.
env.GameTooltip.SetHyperlink = function(self, link)
    self._lines = { link }
end
row._scripts.OnEnter(row)
tip = env.GameTooltip._lines
H.check(tip[1] == "item:" .. CLOTH and #tip == 3 and tip[3]:find("^%d%d/") ~= nil, "an item's line shows the item's tooltip and when")
env.GameTooltip.SetHyperlink = nil
local Money = alice.ns.BankView.Money
local moneyLine = Find(elements, function(e)
    return e.line.source == "bank" and e.line.entry.v == Log.TRADE and e.line.entry.m == 1500
end)
local _, moneyRow = TextOf(moneyLine)
moneyRow._scripts.OnEnter(moneyRow)
tip = env.GameTooltip._lines
H.check(tip[1]:find("Bank Holder", 1, true) ~= nil, "a money line's tooltip tells whose money it is")
H.eq(tip[2], "Balance before | " .. Money(100000), "the bank character's money before")
H.eq(tip[3], "Balance after | " .. Money(101500), "and after")
H.check(#tip == 4 and not tip[1]:find("deposited", 1, true), "not the line again")
-- A line the row cuts short: in the tooltip whole, without how long ago,
-- unless that is all the row cuts.
moneyRow.Text.IsTruncated = function() return true end
moneyRow.Text._width = #alice.ns.LogView.LineText(moneyLine.line, true) * 6
moneyRow._scripts.OnEnter(moneyRow)
H.eq(#env.GameTooltip._lines, 4, "a line cut only in how long ago: not again, the tooltip tells when")
moneyRow.Text._width = 60
moneyRow._scripts.OnEnter(moneyRow)
tip = env.GameTooltip._lines
H.check(#tip == 5 and tip[2]:find("(by trade)", 1, true) and not tip[2]:find("ago", 1, true),
    "cut more: the whole line, without how long ago: " .. tostring(tip[2]))
local postageLine = Find(elements, function(e) return e.line.entry.v == Log.POSTAGE end)
text = TextOf(postageLine)
H.check(text:find("Bank Holder|r |cffff2020withdrew|r", 1, true) and text:find("(postage of a mail to ", 1, true),
    "the postage, paid by the bank character: " .. text)
local codLine = Find(elements, function(e) return e.line.entry.v == Log.COD end)
text = TextOf(codLine)
H.check(text:find("withdrew", 1, true) and text:find("(cash on delivery)", 1, true), "the cash on delivery paid: " .. text)
local vaultLine = Find(elements, function(e) return e.line.source == "vault" and e.line.entry.y == types.repair end)
text, row = TextOf(vaultLine)
H.check(text:find("[Guild vault]", 1, true) and text:find("Olga Price|r withdrew", 1, true) and text:find("for repairs", 1, true),
    "a guild vault line, told apart: " .. text)
row._scripts.OnEnter(row)
tip = env.GameTooltip._lines
H.check(tip[1]:find("Guild vault", 1, true) and tip[2] == "Balance before | " .. Money(10000)
    and tip[3] == "Balance after | " .. Money(9750), "the vault's money before and after")
H.check(tip[4]:find("^~%d%d/%d%d/%d%d%d%d %d%d:00$") ~= nil, "and about when: " .. tostring(tip[4]))
local tabLine = Find(elements, function(e) return e.line.source == "vault" and e.line.entry.i == CLOTH end)
H.check(TextOf(tabLine):find("(Main)", 1, true), "with its tab, as the vault has several")
local moveLine = Find(elements, function(e) return e.line.entry.y == types.move end)
H.check(TextOf(moveLine):find("from Main to Third", 1, true), "a move, from tab to tab")
-- The filters.
local function Filter(index, checked)
    page.LogFilters[index]:SetChecked(checked)
    page.LogFilters[index]._scripts.OnClick(page.LogFilters[index])
    return page.Log.ScrollBox._provider.elements
end
elements = Filter(1, false)
H.check(#elements > 0 and Find(elements, function(e) return e.line.entry.i end) == nil, "without items: money only")
elements = Filter(2, false)
H.check(#elements == 0 and page.Log.Empty:IsShown(), "without money either: nothing")
Filter(1, true)
Filter(2, true)
elements = Filter(4, false)
H.check(Find(elements, function(e) return e.line.source == "vault" end) == nil, "without the guild vault")
elements = Filter(3, false)
H.eq(#elements, 0, "without the bank characters either: nothing")
Filter(3, true)
elements = Filter(4, true)
H.eq(#elements, all, "all of it again")
Errors(world, "subtab")

H.section("Log: words")
H.eq(alice.ns.LogView.Money(15030), "1|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t 50|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t "
    .. "30|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t", "money with its coins")
H.eq(alice.ns.LogView.Money(30), "30|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t", "only the coins it has")
-- The game's own words when the client has them.
env.GUILDBANK_DEPOSIT_FORMAT = "%s ha depositado %s"
H.check(TextOf(tradeLine):find("Alice Smith|r ha depositado", 1, true) ~= nil, "the game's texts, in the client's language")
env.GUILDBANK_DEPOSIT_FORMAT = "%d broken"
H.check(TextOf(tradeLine):find("deposited", 1, true) ~= nil, "and English if the client's text does not fit")
env.GUILDBANK_DEPOSIT_FORMAT = nil

H.section("Log: a bank character at the guild vault")
world:OpenGuildBank(bank, 20000)
world:RunFor(10)
local had = bank.money
bank.env.WithdrawGuildBankMoney(5000)
world:RunFor(10)
bank.env.DepositGuildBankMoney(2000)
world:RunFor(10)
bank.env.WithdrawGuildBankMoney(1000000000)
world:RunFor(15)
world:CloseGuildBank(bank)
log = LogOf(bank, bank)
H.check(Has(log, { a = Log.IN, v = Log.VAULT, w = "", m = 5000, r = had + 5000 }),
    "money it takes from the vault, with the money it had left after")
H.check(Has(log, { a = Log.OUT, v = Log.VAULT, m = 2000, r = had + 3000 }), "money it puts in")
H.eq(#Entries(log, { m = 1000000000 }), 0, "not what the vault refused")
-- The vault already had the same withdrawal by the same character, a bit
-- over an hour before, which the game no longer gives: this one is new.
local vaultLog = Record(bank, bank).gl.e
H.eq(Count(vaultLog, function(e) return e.y == types.withdraw and e.m == 5000 and e.w == "Bank Holder" end), 2,
    "a withdrawal alike an older one the game no longer gives is a new one")
local taken = FindLast(vaultLog, function(e) return e.y == types.withdraw and e.m == 5000 end)
local put = FindLast(vaultLog, function(e) return e.y == types.deposit and e.m == 2000 end)
H.check(taken and taken.w == "Bank Holder" and taken.r == 15000 and put and put.r == 17000,
    "the vault's log is asked for again as its money changes, so the moves show at once")
world:RunFor(150)
elements = page.Log.ScrollBox._provider.elements
local vaultTaken = Find(elements, function(e) return e.line.source == "vault" and e.line.entry.m == 5000 and e.line.pair end)
H.check(vaultTaken and vaultTaken.line.pair and vaultTaken.line.pair.source == "bank", "the vault's line has the bank character's")
H.eq(Find(elements, function(e) return e.line.source == "bank" and e.line.entry.v == Log.VAULT end), nil,
    "which is not listed apart")
H.eq(vaultTaken.line.at, vaultTaken.line.pair.entry.t, "and its time is the bank character's, exact")
text, row = TextOf(vaultTaken)
row._scripts.OnEnter(row)
tip = env.GameTooltip._lines
H.check(tip[1]:find("Guild vault", 1, true) and tip[2] == "Balance before | " .. Money(20000)
    and tip[3] == "Balance after | " .. Money(15000), "its tooltip: the vault's money before and after")
H.check(tip[4]:find("Bank Holder", 1, true) and tip[5] == "Balance before | " .. Money(had)
    and tip[6] == "Balance after | " .. Money(had + 5000), "and the bank character's")
H.check(tip[7]:find("^%d%d/") ~= nil and #tip == 7, "when, exactly: " .. tostring(tip[7]))
-- With the vault's lines hidden, the bank character's shows, with both too.
elements = Filter(4, false)
local own = Find(elements, function(e) return e.line.entry.v == Log.VAULT and e.line.entry.m == 2000 end)
text, row = TextOf(own)
H.check(text:find("[Bank Holder]", 1, true) and text:find("Bank Holder|r deposited", 1, true)
    and text:find("(at the guild vault)", 1, true), "the bank character's line: " .. text)
row._scripts.OnEnter(row)
tip = env.GameTooltip._lines
H.check(tip[1]:find("Bank Holder", 1, true) and tip[2] == "Balance before | " .. Money(had + 5000)
    and tip[4]:find("Guild vault", 1, true) and tip[6] == "Balance after | " .. Money(17000), "its tooltip, both again")
Filter(4, true)
Errors(world, "bank character at the vault")

H.section("Log: money between bank characters")
-- One mails the other money, taken two days later; then they trade money
-- both ways.
world:Mail(bank, "Second Bank", {}, { money = 3000 })
world.base = world.base + 2 * 86400
world:TakeMail(second, #second.inbox, "money")
world:Trade(bank, second, {}, {}, { aMoney = 701, bMoney = 301 })
world:RunFor(2)
-- The same money from a bank character to a member, and from that member
-- to the other bank character: not between them.
world:Mail(bank, "Alice Smith", {}, { money = 999 })
world:Mail(alice, "Second Bank", {}, { money = 999 })
world:TakeMail(second, #second.inbox, "money")
-- Sent, not taken yet.
world:Mail(bank, "Second Bank", {}, { money = 444 })
world:RunFor(150)
elements = page.Log.ScrollBox._provider.elements
local function Listed(m)
    return Count(elements, function(e) return e.line.source == "bank" and e.line.entry.m == m end)
end
local function Line(m)
    return Find(elements, function(e) return e.line.source == "bank" and e.line.entry.m == m end)
end
H.eq(Listed(3000), 1, "money one bank character mailed another: one line")
local mailed = Line(3000)
H.check(mailed.line.bank == bank.guid and mailed.line.entry.a == Log.OUT and mailed.line.entry.v == Log.MAIL
    and mailed.line.pair and mailed.line.pair.bank == second.guid and mailed.line.pair.entry.a == Log.IN,
    "the giver's, with the taker's")
text, row = TextOf(mailed)
H.check(text:find("[Bank Holder]", 1, true) and text:find("Second Bank|r |cffff2020withdrew|r", 1, true)
    and text:find("(by mail)", 1, true), "worded as the giver's: " .. text)
row._scripts.OnEnter(row)
tip = env.GameTooltip._lines
local given, taken = mailed.line.entry, mailed.line.pair.entry
H.check(tip[1]:find("Bank Holder", 1, true) and tip[2] == "Balance before | " .. Money(given.r + 3000)
    and tip[3] == "Balance after | " .. Money(given.r), "its tooltip: the giver's money before and after")
H.check(tip[4]:find("^%d%d/") ~= nil, "when it was sent: " .. tostring(tip[4]))
H.check(tip[5]:find("Second Bank", 1, true) and tip[6] == "Balance before | " .. Money(taken.r - 3000)
    and tip[7] == "Balance after | " .. Money(taken.r), "the taker's")
H.check(#tip == 8 and tip[8]:find("^%d%d/") ~= nil and tip[8] ~= tip[4], "and when it was taken: " .. tostring(tip[8]))
local function IndexOf(fn)
    for index, e in ipairs(elements) do
        if fn(e) then
            return index
        end
    end
end
local postageAt = IndexOf(function(e)
    return e.line.entry.v == Log.POSTAGE and e.line.entry.t == given.t and e.line.entry.m == 30 and e.line.entry.w == "Second Bank"
end)
H.check(postageAt ~= nil, "its postage stays a line of its own: money that left the bank")
H.check(postageAt and postageAt < IndexOf(function(e) return e == mailed end),
    "above the money, newest first: paid after it, at the same time")
H.check(Listed(701) == 1 and Line(701).line.bank == bank.guid and Line(701).line.entry.a == Log.OUT and Line(701).line.pair,
    "a trade, each way: what one gave")
H.check(Listed(301) == 1 and Line(301).line.bank == second.guid and Line(301).line.entry.a == Log.OUT and Line(301).line.pair,
    "and what the other gave")
text, row = TextOf(Line(701))
H.check(text:find("(by trade)", 1, true) ~= nil, "by trade: " .. text)
row._scripts.OnEnter(row)
tip = env.GameTooltip._lines
H.check(#tip == 7 and tip[4]:find("Second Bank", 1, true) and tip[7]:find("^%d%d/") ~= nil, "at once: when, only once")
H.check(Listed(999) == 2 and not Line(999).line.pair and not FindLast(elements, function(e) return e.line.entry.m == 999 end).line.pair,
    "money to and from a member: each line apart")
H.check(Listed(444) == 1 and Line(444).line.bank == bank.guid and not Line(444).line.pair, "money sent, not taken yet: the giver's line alone")
world:TakeMail(second, #second.inbox, "money")
world:RunFor(150)
elements = page.Log.ScrollBox._provider.elements
H.check(Listed(444) == 1 and Line(444).line.bank == bank.guid and Line(444).line.pair, "once taken, with the taker's")
elements = Filter(3, false)
H.eq(Find(elements, function(e) return e.line.source == "bank" end), nil, "without the bank characters: neither")
Filter(3, true)
-- Entries alike that are not the same money.
local At = world:ServerTime()
local function Pairs(bankLog, secondLog)
    local guild = H.DeepCopy(alice.ns.Data.CurrentGuild(false))
    guild.members[bank.guid].lg = bankLog
    guild.members[second.guid].lg = secondLog
    return Count(alice.ns.Log.Lines(guild), function(line)
        return line.source == "bank" and line.entry.a == Log.OUT and line.pair ~= nil
    end)
end
local function E(t, a, v, w, m)
    return { t = At + t, a = a, v = v, w = w, m = m }
end
H.eq(Pairs({ E(0, Log.OUT, Log.MAIL, "Second Bank", 50) }, { E(10 * 86400, Log.IN, Log.MAIL, "Bank Holder", 50) }), 1,
    "a mail taken days after it was sent")
H.eq(Pairs({ E(0, Log.OUT, Log.MAIL, "Second Bank", 50) }, { E(-HOUR, Log.IN, Log.MAIL, "Bank Holder", 50) }), 0,
    "not money taken before it was sent")
H.eq(Pairs({ E(0, Log.OUT, Log.MAIL, "Second Bank", 50) }, { E(40 * 86400, Log.IN, Log.MAIL, "Bank Holder", 50) }), 0,
    "nor after the game would have sent it back")
H.eq(Pairs({ E(0, Log.OUT, Log.TRADE, "Second Bank", 50) }, { E(HOUR, Log.IN, Log.TRADE, "Bank Holder", 50) }), 0,
    "a trade is written down by both at once")
H.eq(Pairs({ E(0, Log.OUT, Log.MAIL, "Second Bank", 50) }, { E(10, Log.IN, Log.TRADE, "Bank Holder", 50) }), 0,
    "given one way, taken another: not the same")
H.eq(Pairs({ E(0, Log.OUT, Log.MAIL, "Second Bank", 50) }, { E(10, Log.IN, Log.MAIL, "Bank Holder", 51) }), 0,
    "nor other money")
H.eq(Pairs({ E(0, Log.OUT, Log.MAIL, "Second Bank", 50), E(60, Log.OUT, Log.MAIL, "Second Bank", 50) },
    { E(90, Log.IN, Log.MAIL, "Bank Holder", 50) }), 1, "two mails alike, one taken: one pair")
Errors(world, "between bank characters")

H.section("Log: nobody changes it")
-- Not even a bank character its own entries: the log is only added to.
world:Mail(bank, "Olga Price", {}, { money = 4321 })
world:RunFor(150)
local bankEnv = bank.env
bankEnv.GuildBankAltsGuildTab._scripts.OnClick(bankEnv.GuildBankAltsGuildTab)
local bankPage = bankEnv.GuildBankAltsGuildPanel
bankPage.SubTabs.Tabs[3]._scripts.OnClick(bankPage.SubTabs.Tabs[3])
local own = Find(bankPage.Log.ScrollBox._provider.elements, function(e) return e.line.entry.m == 4321 end)
local ownRow = H.NewObject(bank, "Frame")
bankPage.Log.ScrollBox._view.init(ownRow, own)
local kept = H.DeepCopy(LogOf(bank, bank))
ownRow._scripts.OnEnter(ownRow)
ownRow._scripts.OnMouseUp(ownRow, "RightButton")
ownRow._scripts.OnMouseUp(ownRow, "LeftButton")
H.check(ns.Same(LogOf(bank, bank), kept), "clicking its own lines changes nothing")
H.eq(Log.Delete, nil, "there is no way to delete an entry")
world:RunFor(150)
H.check(ns.Same(LogOf(alice, bank), kept), "and the guild has it as it was")
Errors(world, "unchanged")

H.section("Log: limits")
local before = #LogOf(bank, bank)
for i = 1, 100 do
    world:Trade(bank, alice, {}, { [1] = { CLOTH, i } })
end
world:RunFor(2)
log = LogOf(bank, bank)
H.eq(#log, ns.Pack.LIMITS.log, "the log keeps its newest entries, up to its limit")
H.eq(log[#log].n, 100, "the newest last")
H.check(log[1].v == Log.TRADE and log[1].i == CLOTH and log[1].n == 1, "the older entries went")
-- Items with long item strings: the record stays within its size.
local record = Record(bank, bank)
for i = 1, 100 do
    record.lg[i].s = ("item:%d:%s"):format(record.lg[i].i, string.rep("1:", 100) .. i)
end
world:Trade(bank, alice, {}, { [1] = { HERB, 1 } })
world:RunFor(2)
record = Record(bank, bank)
H.check(ns.Pack.RecordSize(bank.guid, record) <= 16000 and #record.lg < 100, "the oldest entries go first to keep the record small enough")
H.check(record.lg[#record.lg].i == HERB, "the newest stays")
Errors(world, "limits")

H.section("Log: records")
local Pack, Data = ns.Pack, ns.Data
local t = ns.Now()
local full = {
    t = t, n = "Bank Holder", av = 300,
    lg = {
        { t = t - 100, a = 1, v = 1, w = "Alice Smith", i = CLOTH, n = 10 },
        { t = t - 100, a = 2, v = 2, w = "", m = 50, r = 1000 },
        { t = t - 5, a = 1, v = 4, w = "Auction House", i = SWORD, n = 1, s = "item:12345:1900" },
    },
    gl = { t = t - 1, tn = { "Main", "" }, e = {
        { t = t - 9000, y = 3, w = "Olga Price", i = ORE, n = 3, b = 1, d = 2 },
        { t = t - 5000, y = 4, w = "Olga Price", m = 250, r = 0 },
        { t = t - 5000, y = 6, w = "", m = 0 },
    } },
}
local _, back = Pack.ReadRecord(Pack.Reader(Pack.RecordString(bank.guid, full)))
H.check(ns.Same(back, full), "both logs, packed and read back")
H.check(ns.Same(Data.CleanRecord(back, t), back), "and checked")
-- How the vault's log copy was merged, after the guild's options and the
-- guild vault, empty.
full.lf = Log.FORMAT
_, back = Pack.ReadRecord(Pack.Reader(Pack.RecordString(bank.guid, full)))
H.check(back.lf == Log.FORMAT and back.cf == nil and back.gv == nil and ns.Same(Data.CleanRecord(back, t), back),
    "how the vault's log was merged, packed and read back")
full.lf = nil
local function Bad(label, change)
    local copy = H.DeepCopy(full)
    change(copy)
    H.eq(Data.CleanRecord(copy, t), nil, "refused: " .. label)
end
Bad("entries out of order", function(r) r.lg[1].t = t end)
Bad("an entry later than the record", function(r) r.lg[3].t = t + 10 end)
Bad("an unknown way", function(r) r.lg[1].v = 9 end)
Bad("both an item and money", function(r) r.lg[1].m = 5 end)
Bad("no count", function(r) r.lg[1].n = 0 end)
Bad("money left that cannot be", function(r) r.lg[2].r = -1 end)
Bad("an escape sequence in a name", function(r) r.lg[1].w = "|" end)
Bad("an unknown vault entry", function(r) r.gl.e[2].y = 42 end)
Bad("a tab that cannot be", function(r) r.gl.e[1].d = 9 end)
Bad("a vault entry later than its read", function(r) r.gl.e[3].t = t end)
local stats = Data.Stats(full)
local without = H.DeepCopy(full)
without.lg, without.gl = nil, nil
H.check(stats > Data.Stats(without), "a copy without the logs counts as less complete")

H.section("Log: a bank character who loses the rank")
before = #LogOf(bank, bank)
for _, member in ipairs(world.roster) do
    if member.guid == bank.guid then
        member.rank, member.rankIndex = "Miembro", 3
    end
end
world:RosterChanged()
world:FireEvent(bank, "GUILD_ROSTER_UPDATE", true)
world:RunFor(150)
world:Trade(bank, alice, {}, { [1] = { HERB, 2 } })
world:RunFor(2)
H.eq(#LogOf(bank, bank), before, "writes nothing more down")
world:RunFor(120)
H.check(#LogOf(alice, bank) > 0, "and its log stays")
Errors(world, "rank")
