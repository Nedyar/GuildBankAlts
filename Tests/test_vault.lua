local H = ...

-- The guild vault, the game's own guild bank (Vault.lua): read by whoever
-- opens it, its tabs shared with the guild, shown as one more bank in the
-- Bank subtab (BankView.lua), each member seeing the tabs their rank may
-- view in the game.

local function Errors(world, label)
    H.eq(#world.errors, 0, "no errors: " .. label)
    for _, err in ipairs(world.errors) do
        print("   " .. err)
    end
    world.errors = {}
end

local CLOTH, HERB, SWORD = 2589, 8545, 12345
local SWORD_LINK = "|cff1eff00|Hitem:12345:1900:::::-17:12345:60:::::|h[Item12345]|h|r"

local world = H.NewWorld({ seed = 31, senderFormat = "short", strictWhispers = true, communities = H.FakeCommunities })
local master = world:NewClient("Guild Master", { rank = "GM", rankIndex = 0 })
local olga = world:NewClient("Olga Price", { rank = "Oficial", rankIndex = 1 })
local alice = world:NewClient("Alice Smith", { rank = "Miembro", rankIndex = 3 })
local bob = world:NewClient("Bob Jones", { rank = "Miembro", rankIndex = 3 })
local rookie = world:NewClient("Rex Rookie", { rank = "Recluta", rankIndex = 4 })
local bank = world:NewClient("Bank Holder", {
    rank = "Banco", rankIndex = 5, containers = { [0] = { size = 16, [1] = { CLOTH, 3 } } },
})
local MATERIALS = world:VaultTab("Materials", { Miembro = true, Oficial = true, Banco = true })
local OFFICERS = world:VaultTab("Officers", { Oficial = true })
local SPARE = world:VaultTab("", { Miembro = true, Oficial = true, Banco = true }, 0)
world:VaultSlot(MATERIALS, 1, CLOTH, 20)
world:VaultSlot(MATERIALS, 2, CLOTH, 15)
world:VaultSlot(MATERIALS, 50, SWORD, 1, SWORD_LINK)
world:VaultSlot(OFFICERS, 1, HERB, 5)
for _, client in ipairs({ master, olga, alice, bob, rookie, bank }) do
    world:Login(client)
end
world:RunFor(120)

local function View(client)
    return client.ns.Vault.View(client.ns.Data.CurrentGuild(false))
end

local function Read(client)
    return client.ns.Data.GetOwnRecord(false).gv
end

-- A client at the vault for a while, then away, and the guild synced.
local function Visit(client)
    world:OpenGuildBank(client, 5000)
    world:RunFor(10)
    world:CloseGuildBank(client)
    world:RunFor(200)
end

H.section("Guild vault: read by whoever opens it")
H.eq(View(alice), nil, "nobody opened it with the addon: nothing to show")
world:OpenGuildBank(alice, 5000)
world:RunFor(10)
H.eq(alice.vaultQueries, 2, "the tabs her rank may view are asked for, one at a time")
local read = Read(alice)
H.check(read and read.rk == "miembro" and read.vw == 5 and read.nt == 3, "her rank, the tabs it may view, and how many the vault has")
local materials = read and read.tb[MATERIALS]
H.check(materials and materials.n == "Materials" and materials.ic == 133784 and materials.s[1].i == CLOTH and materials.s[1].n == 20
    and materials.s[2].n == 15 and materials.s[3] == nil, "a tab, slot by slot, with its name and icon")
H.check(materials and materials.s[50].i == SWORD and materials.s[50].s ~= nil, "an item's string when it says more than its kind")
H.check(read and read.tb[SPARE] and next(read.tb[SPARE].s) == nil and read.tb[SPARE].ic == 0, "an empty tab too")
H.check(read and read.tb[OFFICERS] == nil, "not one her rank may not view")
world:CloseGuildBank(alice)
world:RunFor(200)
Errors(world, "read")

H.section("Guild vault: each rank sees the tabs it may view")
local view = View(bob)
H.check(view and view.known and #view.tabs == 2 and view.tabs[1].index == MATERIALS and view.tabs[2].index == SPARE,
    "a member of her rank, who never opened it, sees the tabs it may view")
H.check(view and view.tabs[1].slots[1].n == 20, "as she read them")
view = View(olga)
H.check(view and not view.known and #view.tabs == 0, "an officer, while nobody of her rank opened it: none, not knowing which")
view = View(master)
H.check(view and view.known and #view.tabs == 2, "the guild master sees every tab read")
-- The officer opens it: her rank views all three. The two the member read,
-- alike and recent, are left to the member's read.
Visit(olga)
read = Read(olga)
H.check(read and read.vw == 7 and read.tb[OFFICERS] and read.tb[OFFICERS].s[1].i == HERB, "an officer reads the officers' tab")
H.check(read and read.tb[MATERIALS] == nil and read.tb[SPARE] == nil, "not again the tabs read alike a moment ago")
H.eq(#View(olga).tabs, 3, "she sees the three")
H.eq(#View(bob).tabs, 2, "a member, still two")
H.eq(#View(master).tabs, 3, "the guild master, the three")
-- A rank that may view no tab.
Visit(rookie)
H.eq(rookie.vaultQueries, nil, "a rank that may view no tab asks for none")
view = View(rookie)
H.check(view and view.known and not view.any and #view.tabs == 0, "and sees none, knowing it")
-- The game lets the members view the officers' tab: once one of them opens
-- the vault, the others see it too.
world.vault.tabs[OFFICERS].viewable.Miembro = true
Visit(alice)
H.check(Read(alice).vw == 7, "the member's read tells her rank may view it now")
H.eq(#View(bob).tabs, 3, "the other member sees it too")
world.vault.tabs[OFFICERS].viewable.Miembro = nil
Visit(alice)
H.eq(#View(bob).tabs, 2, "and no longer, once the game no longer lets them")
Errors(world, "ranks")

H.section("Guild vault: the guild keeps the newest read of each tab")
world:VaultSlot(MATERIALS, 3, HERB, 2)
world:OpenGuildBank(bob, 5000)
world:RunFor(10)
read = Read(bob)
H.check(read and read.tb[MATERIALS] and read.tb[MATERIALS].s[3].i == HERB, "a tab that changed is read again")
H.check(read and read.tb[SPARE] == nil, "one alike, read a moment ago, is not")
-- While the vault is open, a change in a tab is read too.
world:VaultSlot(MATERIALS, 4, CLOTH, 1)
world:VaultPush(bob, MATERIALS)
world:RunFor(2)
H.check(Read(bob).tb[MATERIALS].s[4] ~= nil, "a change while the vault is open is read too")
world:CloseGuildBank(bob)
world:RunFor(200)
read = Read(alice)
H.check(read and read.tb[MATERIALS] == nil and read.tb[SPARE] ~= nil, "a member whose read of a tab is older drops it, keeping the others")
local copies = 0
for _, record in pairs(master.ns.Data.CurrentGuild(false).members) do
    if record.gv and record.gv.tb[MATERIALS] then
        copies = copies + 1
    end
end
H.eq(copies, 1, "the guild keeps one read of each tab, its last")
H.check(View(alice).tabs[1].slots[3].i == HERB and View(master).tabs[1].slots[4].n == 1, "everyone sees it")
-- The game not answering for a tab: what the client last had of it (here,
-- unlike the last read) is not read.
alice.vaultSlots[SPARE] = { [1] = { itemID = CLOTH, count = 2 } }
local query = alice.env.QueryGuildBankTab
alice.env.QueryGuildBankTab = function() end
world:OpenGuildBank(alice, 5000)
world:RunFor(20)
world:CloseGuildBank(alice)
alice.env.QueryGuildBankTab = query
world:RunFor(200)
H.check(next(View(bob).tabs[2].slots) == nil and Read(alice).tb[SPARE] ~= nil, "a tab the game gave nothing for keeps its last read")
alice.vaultSlots[SPARE] = {}
Errors(world, "newest")

H.section("Guild vault: in the Bank subtab")
local env = bob.env
env.GuildBankAltsGuildTab._scripts.OnClick(env.GuildBankAltsGuildTab)
local page = env.GuildBankAltsGuildPanel
local bankView = page.Bank
local menu = bankView.Dropdown._menu
H.check(#menu == 2 and menu[1].text == "Guild vault" and menu[2].text == "Bank Holder", "the guild vault first, then the bank characters")
H.eq(bankView.Dropdown._text, "Guild vault", "shown first, our rank seeing some of its tabs")
H.eq(bob.ns.BankView.SelectedBank(), bob.ns.BankView.VAULT, "(the guild vault shown)")
H.check(bankView.layout.rows == 7 and bankView.layout.columns == 7, "a tab's 98 slots, laid out as the game's")
local function TabButtons()
    local list = {}
    for _, button in ipairs(bankView.Bags) do
        if button:IsShown() then
            list[#list + 1] = button
        end
    end
    return list
end
local tabs = TabButtons()
H.check(#tabs == 2 and tabs[1].entry.kind == "tab" and tabs[1].entry.tab.index == MATERIALS and tabs[2].entry.tab.index == SPARE,
    "its tabs we may see, where the bags go")
H.check(tabs[1].Selected:IsShown() and not tabs[2].Selected:IsShown(), "the first one shown")
local first = bankView.Columns[1].Slots[1]
H.check(first.item and first.item.i == CLOTH and first.item.n == 20, "its first slot")
local sword = bankView.Columns[4].Slots[8]
H.check(sword.item and sword.item.i == SWORD, "slot 50 where the game has it: fourth column, top right")
local lines = {}
local addLine = rawget(env.GameTooltip, "AddLine")
rawset(env.GameTooltip, "AddLine", function(_, text)
    lines[#lines + 1] = text
end)
first._scripts.OnEnter(first)
H.check(lines[1] == "36 in this bank" and #lines == 1, "how many the tabs we see hold of it, and no request")
first._scripts.OnClick(first, "RightButton")
H.check(env.GuildBankAltsRequestForm == nil or not env.GuildBankAltsRequestForm:IsShown(), "right-click asks for nothing")
H.check(page.Hint:GetText():find("The guild vault: each tab as a member of the guild last saw it.", 1, true) == 1, "the hint tells what it is")
H.check(not page.Send:IsEnabled(), "and nothing to mail it")
lines = {}
bankView.Clock._scripts.OnEnter(bankView.Clock)
H.check(lines[1] and lines[1]:find("^Materials seen ") and lines[2] and lines[2]:find("^#3 seen "), "the clock tells when each tab was seen")
lines = {}
tabs[2]._scripts.OnEnter(tabs[2])
H.check(lines[1] and lines[1]:find("^Seen ") ~= nil, "a tab's tooltip too")
rawset(env.GameTooltip, "AddLine", addLine)
tabs[2]._scripts.OnClick(tabs[2])
tabs = TabButtons()
H.check(bankView.vaultTab == SPARE and tabs[2].Selected:IsShown() and not tabs[1].Selected:IsShown()
    and bankView.Columns[1].Slots[1].item == nil, "a tab clicked: its slots shown")
bankView.Search:SetText("2589")
bankView.Search._scripts.OnTextChanged(bankView.Search)
-- (once the items' names are known: the game loads them a moment later)
world:RunFor(2)
tabs = TabButtons()
H.check(not tabs[1].entry.dim and tabs[2].entry.dim and tabs[2].Icon:GetAlpha() < 1, "a search dims the tabs with nothing that matches")
bankView.Search:SetText("")
bankView.Search._scripts.OnTextChanged(bankView.Search)
menu = bankView.Dropdown._menu
menu[2].setSelected(menu[2].data)
H.check(page.Hint:GetText():find("Right-click an item to request it.", 1, true) == 1 and page.Send:IsEnabled(),
    "a bank character chosen: its hint and mail")
-- A rank that may view no tab, or not known yet: a bank character shown
-- first; the guild vault, chosen, tells why nothing shows, over the slots'
-- black background (a frame's children draw over all of its own regions: on
-- the view, the slots' frame hid it).
local function EmptyText(client)
    local clientEnv = client.env
    clientEnv.GuildBankAltsGuildTab._scripts.OnClick(clientEnv.GuildBankAltsGuildTab)
    local subtab = clientEnv.GuildBankAltsGuildPanel.Bank
    local entries = subtab.Dropdown._menu
    H.check(entries[1].text == "Guild vault" and subtab.Dropdown._text == "Bank Holder",
        client.name .. ": the guild vault first, a bank character shown")
    entries[1].setSelected(entries[1].data)
    return subtab.Empty:IsShown() and subtab.Empty._parent == subtab.Items and subtab.Empty:GetText()
end
H.eq(EmptyText(rookie), "Your rank may not see any of the guild vault's tabs.", "a rank that may view no tab is told so")
H.eq(EmptyText(bank), "Nobody of your rank has opened the guild vault with this addon yet: which of its tabs your rank may see is not known.",
    "a rank nobody of which opened it is told so")
Errors(world, "subtab")

H.section("Guild vault: packed")
local Pack, Data = olga.ns.Pack, olga.ns.Data
local own = olga.ns.Data.GetOwnRecord(false)
local now = olga.ns.Now()
local _, back = Pack.ReadRecord(Pack.Reader(Pack.RecordString(olga.guid, own)))
local clean = Data.CleanRecord(back, now)
H.check(clean and olga.ns.Same(clean.gv, own.gv), "a read packs and reads back as it was")
local function Refused(change)
    local copy = H.DeepCopy(own)
    change(copy.gv)
    _, back = Pack.ReadRecord(Pack.Reader(Pack.RecordString(olga.guid, copy)))
    return Data.CleanRecord(back, now) == nil
end
H.check(Refused(function(gv) gv.tb[OFFICERS].s[99] = { i = CLOTH, n = 1 } end), "a slot past a tab's 98: the record refused")
H.check(Refused(function(gv) gv.vw = 256 end), "tabs past the vault's 8")
H.check(Refused(function(gv) gv.tb[OFFICERS].t = gv.rt + 1 end), "a tab read after the read")
-- A read in a later format: skipped, the record kept.
local plain = H.DeepCopy(own)
plain.gv = nil
local reader = Pack.Reader(Pack.RecordString(olga.guid, plain))
reader:UInt()
local body = reader.s:sub(reader.pos)
local later = Pack.Writer()
later:UInt(2)
later:Str("something new")
local fields = Pack.Writer()
fields:Str("")
fields:Str(later:Result())
local whole = Pack.Writer()
whole:Str(body .. fields:Result())
_, back = Pack.ReadRecord(Pack.Reader(whole:Result()))
clean = Data.CleanRecord(back, now)
H.check(clean ~= nil and clean.gv == nil, "a read in a later format is skipped, the record kept")
Errors(world, "packed")

H.section("Guild vault: within a record's size")
local big = H.NewWorld({ seed = 37, senderFormat = "short", strictWhispers = true })
local gm = big:NewClient("Guild Master", { rank = "GM", rankIndex = 0 })
for tab = 1, 8 do
    big:VaultTab("Tab " .. tab)
    for slot = 1, 98 do
        local id = 20000 + tab * 100 + slot
        big:VaultSlot(tab, slot, id, 1, ("|cff1eff00|Hitem:%d:%d:::::%d:12345:60:::::|h[Item%d]|h|r"):format(id, 1000 + slot, -(slot * 7), id))
    end
end
big:Login(gm)
big:RunFor(30)
big:OpenGuildBank(gm, 0)
big:RunFor(60)
big:CloseGuildBank(gm)
local record = gm.ns.Data.GetOwnRecord(false)
read = record.gv
local filled = 0
for _, tab in pairs(read and read.tb or {}) do
    for _ in pairs(tab.s) do
        filled = filled + 1
    end
end
H.eq(filled, 8 * 98, "a full vault: every tab, every slot")
H.check(read and gm.ns.Pack.VaultSize(read) <= gm.ns.Pack.LIMITS.vault, "within what a read may weigh")
H.check(read and read.tb[1].s[1].s ~= nil and read.tb[8].s[1].s == nil, "the last tabs' item strings go first")
H.check(gm.ns.Pack.RecordSize(gm.guid, record) < gm.ns.Pack.MAX_RECORD, "the record within its size")
Errors(big, "size")
