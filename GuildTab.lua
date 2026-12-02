-- GuildTab.lua: a "Guild Bank" tab on the guild window, under Blizzard's
-- own side tabs (Chat, Roster, Guild Info...). Its subtabs:
--   - Bank: what the guild's bank characters hold (BankView.lua), and a
--     button to mail the one shown (MailToBank.lua);
--   - Requests: the members' withdrawal requests (RequestList.lua);
--   - Log: what came into the bank and went out of it, the bank
--     characters' and the guild vault's (LogView.lua).
--
-- It only hooks and reads Blizzard's frames, as Guild Professions & Recipes
-- does with its own tab. It never changes the guild window's display mode,
-- which would taint the window. Instead, it makes Blizzard's view invisible
-- while its panel is open, and closes as soon as one of Blizzard's tabs is
-- clicked.
--
-- Other addons' panels on the guild window. Every addon that adds a side
-- tab with a panel like this one registers in the shared list
-- GuildWindowAddonPanels: { { id, order, tab, Close }... }. Opening a
-- panel closes the others (Close returns the Blizzard tab that was
-- selected before them), and each tab goes under those of a lower order
-- (Guild Professions & Recipes is 10, this addon 20). Neither addon needs
-- the other: alone, each works the same.
local _, ns = ...
local L = ns.L

local GuildTab = {}
ns.GuildTab = GuildTab

local ID, ORDER = "GuildBankAlts", 20
local PANELS = "GuildWindowAddonPanels"
local ICON = "Interface\\Icons\\INV_Misc_Bag_10"
local TAB_GAP = 20          -- between Blizzard's tabs
local TAB_LEVEL = 510       -- Blizzard's tabs' frame level
local PAGE_LEVEL = 1250     -- over everything in the content (the chat's edit box is at 1200)
-- Blizzard's tabs, top to bottom.
local BLIZZARD_TABS = { "ChatTab", "RosterTab", "GuildBenefitsTab", "GuildInfoTab", "GuildPreferredPlaySettingsTab" }
-- Guild Professions & Recipes before 0.9.1 adds its tab without registering.
local OLD_TABS = { { name = "GuildProfessionsRecipesGuildTab", order = 10 } }

local communities, tab, page
local microMark      -- on the micro menu's button (CreateMicroMark)
local remembered     -- the Blizzard tab that was selected when our panel opened
local hiddenChatBar  -- the chat's scroll bar, while our panel hides it
local faded = {}     -- [Blizzard frame] = its alpha, while our panel hides it
local SUBTABS = { "bank", "requests", "log" }
local selected = 1
-- The request list's filters.
local onlyOpen, onlyMine = false, false
-- The log's: what it shows.
local logFilters = { items = true, money = true, banks = true, vault = true }

-- The shared list -------------------------------------------------------------------

local function Panels()
    local panels = _G[PANELS]
    if type(panels) ~= "table" then
        panels = {}
        _G[PANELS] = panels
    end
    return panels
end

local function Registered(frame)
    for _, entry in ipairs(Panels()) do
        if entry.tab == frame then
            return true
        end
    end
    return false
end

-- The tab ours goes under: the lowest of Blizzard's shown, or another
-- addon's of a lower order.
local function TabAbove()
    local above, aboveOrder
    for _, entry in ipairs(Panels()) do
        if entry.id ~= ID and type(entry.order) == "number" and entry.order < ORDER and entry.tab
                and (not aboveOrder or entry.order > aboveOrder) then
            above, aboveOrder = entry.tab, entry.order
        end
    end
    for _, old in ipairs(OLD_TABS) do
        local frame = _G[old.name]
        if frame and not Registered(frame) and old.order < ORDER and (not aboveOrder or old.order > aboveOrder) then
            above, aboveOrder = frame, old.order
        end
    end
    return above
end

-- Blizzard's notification mark, as its Roster tab shows it for applicants:
-- centred on parent's top right corner (moved by x, y), on a frame of its
-- own, over parent, so none of parent's glows (selected, pointed at) covers
-- it. At the atlas's own size. Hidden at first.
function GuildTab.NewMark(parent, x, y)
    local mark = CreateFrame("Frame", nil, parent)
    mark:SetSize(1, 1)
    mark:SetPoint("CENTER", parent, "TOPRIGHT", x or 0, y or 0)
    mark.Icon = mark:CreateTexture(nil, "OVERLAY")
    mark.Icon:SetAtlas("communities-icon-notification", true)
    mark.Icon:SetPoint("CENTER")
    mark:Hide()
    return mark
end

-- Subtabs ---------------------------------------------------------------------------

local function UpdateSubTabs()
    local waiting = ns.RequestList.ForMe()
    local texts = {
        L["Bank"],
        waiting > 0 and ("%s (%d)"):format(L["Requests"], waiting) or L["Requests"],
        L["Log"],
    }
    for i, subtab in ipairs(page.SubTabs.Tabs) do
        subtab:SetText(texts[i])
        PanelTemplates_TabResize(subtab, 0)
    end
    PanelTemplates_SetTab(page.SubTabs, selected)
    -- The mark on the top right corner of the Requests subtab's art, not of
    -- its frame: the art stands at the frame's bottom, shorter than it, and
    -- shorter still while not selected (PanelTopTabButtonMixin).
    local requests = page.SubTabs.Tabs[2]
    local art = (selected == 2 and requests.MiddleActive or requests.Middle) or requests
    requests.Mark:ClearAllPoints()
    requests.Mark:SetPoint("CENTER", art, "TOPRIGHT", 0, -2)
    requests.Mark:SetShown(waiting > 0)
end

local UpdateBadge

-- The hint under the Bank subtab: how to ask a bank character for items,
-- or, with the guild vault shown, where its items are taken.
function GuildTab.UpdateHint()
    if not page or not page.Hint then
        return
    end
    if ns.BankView.SelectedBank() == ns.BankView.VAULT then
        page.Hint:SetText(L["The guild vault: each tab as a member of the guild last saw it."] .. "\n"
            .. L["Its items are taken at a guild vault, as the game lets your rank."])
    else
        page.Hint:SetText(L["Right-click an item to request it."] .. "\n"
            .. L["By mail: %s per stack, cash on delivery. In person: free."]
                :format(ns.BankView.Coin(ns.Requests.MAIL_FEE, "Copper")))
    end
end

local function RefreshPage()
    if not page or not page:IsShown() then
        return
    end
    local shown = SUBTABS[selected]
    UpdateSubTabs()
    UpdateBadge()
    page.Bank:SetShown(shown == "bank")
    page.Hint:SetShown(shown == "bank")
    page.Send:SetShown(shown == "bank")
    page.Requests:SetShown(shown == "requests")
    page.Log:SetShown(shown == "log")
    for _, check in ipairs({ page.OnlyOpen, page.OnlyMine }) do
        check:SetShown(shown == "requests")
        check.Label:SetShown(shown == "requests")
    end
    for _, button in ipairs({ page.DeleteRejected, page.RejectShort }) do
        local state = shown == "requests" and ns.RequestList.BulkState(button.action)
        button:SetShown(state and state.shown or false)
        button:SetEnabled(state and state.enabled or false)
    end
    for _, check in ipairs(page.LogFilters) do
        check:SetShown(shown == "log")
        check.Label:SetShown(shown == "log")
    end
    if shown == "bank" then
        ns.BankView.Refresh(page.Bank)
    elseif shown == "requests" then
        ns.RequestList.Show(page.Requests, onlyOpen, onlyMine)
    else
        ns.LogView.Show(page.Log, logFilters)
    end
end
GuildTab.Refresh = RefreshPage

local function SelectSubTab(index)
    if SOUNDKIT and SOUNDKIT.IG_CHARACTER_INFO_TAB then
        PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
    end
    selected = index
    RefreshPage()
end

-- A filter of the request list: a checkbox whose label takes clicks too.
local function FilterCheck(text, checked, onClick)
    local check = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
    check:SetSize(22, 22)
    check:SetChecked(checked)
    check.Label = page:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    check.Label:SetPoint("LEFT", check, "RIGHT", 2, 0)
    check.Label:SetText(text)
    check:SetHitRectInsets(0, -(check.Label:GetStringWidth() + 2), 0, 0)
    check:SetScript("OnClick", function(self)
        onClick(self:GetChecked() == true)
        RefreshPage()
    end)
    return check
end

-- A button under the request list acting on several requests at once:
-- action is RequestList.BulkState's.
local function BulkButton(action, text)
    local button = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    button.action = action
    button:SetText(text)
    button:SetSize(math.max(button:GetTextWidth() + 32, 110), 22)
    button:SetMotionScriptsWhileDisabled(true)
    button:SetScript("OnClick", function(self)
        ns.RequestList.BulkRun(self.action)
    end)
    button:SetScript("OnEnter", ns.RequestList.BulkOnEnter)
    button:SetScript("OnLeave", GameTooltip_Hide)
    return button
end

-- Above the window's inset, where Guild Info has its headings.
local function CreateSubTabs()
    local holder = CreateFrame("Frame", nil, page)
    holder:SetAllPoints(page.Content)
    local tabs = {}
    for i in ipairs(SUBTABS) do
        local subtab = CreateFrame("Button", nil, holder, "PanelTopTabButtonTemplate")
        subtab:SetID(i)
        if i == 1 then
            subtab:SetPoint("BOTTOMLEFT", page.Content, "TOPLEFT", 4, -2)
        else
            subtab:SetPoint("LEFT", tabs[i - 1], "RIGHT", 2, 0)
        end
        subtab:SetScript("OnClick", function(self)
            SelectSubTab(self:GetID())
        end)
        tabs[i] = subtab
    end
    -- On the Requests subtab, the mark of the guild tab: what it counts
    -- (placed by UpdateSubTabs).
    tabs[2].Mark = GuildTab.NewMark(tabs[2])
    holder.Tabs = tabs
    PanelTemplates_SetNumTabs(holder, #tabs)
    page.SubTabs = holder
end

-- The panel ------------------------------------------------------------------------

-- Blizzard's view is made invisible while our panel is open (SetAlpha runs
-- none of its code), so the window's own background, inset and borders show
-- around our panel exactly as in its other tabs. These are every piece its
-- views show, but the communities list.
local function ContentFrames()
    local names = { PostingExpirationText = true }
    for _, mode in pairs(COMMUNITIES_FRAME_DISPLAY_MODES or {}) do
        for _, name in ipairs(mode) do
            names[name] = true
        end
    end
    names.CommunitiesList, names.CommunitiesListDropdown = nil, nil
    local list = {}
    for name in pairs(names) do
        local subframe = communities[name]
        if type(subframe) == "table" and subframe.SetAlpha then
            list[#list + 1] = subframe
        end
    end
    return list
end

local function FadeContent()
    for _, subframe in ipairs(ContentFrames()) do
        if faded[subframe] == nil then
            faded[subframe] = subframe:GetAlpha()
            subframe:SetAlpha(0)
        end
    end
end

local function RestoreContent()
    for subframe, alpha in pairs(faded) do
        subframe:SetAlpha(alpha)
    end
    wipe(faded)
end

-- restore: put back the selection on Blizzard's tab that was selected; not
-- when one of Blizzard's tabs was just clicked, which marks itself, nor
-- when another addon's panel takes over.
local function HidePage(restore)
    if not page:IsShown() then
        return
    end
    page:Hide()
    tab:SetChecked(false)
    if restore and remembered then
        remembered:SetChecked(true)
    end
    remembered = nil
    if hiddenChatBar then
        hiddenChatBar:Show()
        hiddenChatBar = nil
    end
    RestoreContent()
end

-- For the shared list: closes our panel for another addon's, and gives it
-- the Blizzard tab that was selected before ours.
local function Close()
    if not page or not page:IsShown() then
        return nil
    end
    local before = remembered
    HidePage(false)
    return before
end

local function ShowPage()
    if page:IsShown() then
        return
    end
    remembered = nil
    for _, entry in ipairs(Panels()) do
        if entry.id ~= ID and type(entry.Close) == "function" then
            local ok, before = pcall(entry.Close)
            remembered = remembered or (ok and before or nil)
        end
    end
    for _, key in ipairs(BLIZZARD_TABS) do
        local other = communities[key]
        if other then
            if other:GetChecked() then
                remembered = remembered or other
            end
            other:SetChecked(false)
        end
    end
    tab:SetChecked(true)
    FadeContent()
    -- The chat's scroll bar is on a higher layer (HIGH strata) than the
    -- whole window: invisible with the chat, it would still take clicks.
    local chatBar = communities.Chat and communities.Chat.ScrollBar
    if chatBar and chatBar:IsShown() then
        chatBar:Hide()
        hiddenChatBar = chatBar
    end
    page:Show()
    RefreshPage()
end

local function CreatePage()
    -- It draws nothing of its own: it holds our frames and keeps the mouse
    -- off Blizzard's invisible view, from right of the communities list's
    -- scroll bar to the window's edges.
    page = CreateFrame("Frame", "GuildBankAltsGuildPanel", communities)
    page:SetFrameLevel(PAGE_LEVEL)
    page:SetPoint("TOPLEFT", communities.CommunitiesList, "TOPRIGHT", 18, 0)
    page:SetPoint("BOTTOMRIGHT", communities, "BOTTOMRIGHT", -4, 4)
    page:EnableMouse(true)

    -- Inside the window's inset, where the game puts its Guild Info panel.
    page.Content = CreateFrame("Frame", nil, page)
    page.Content:SetPoint("TOPLEFT", communities.CommunitiesList, "TOPRIGHT", 24, -40)
    page.Content:SetPoint("BOTTOMRIGHT", communities, "BOTTOMRIGHT", -12, 30)

    page.Bank = ns.BankView.Create(page.Content)
    page.Requests = ns.RequestList.Create(page.Content)
    page.Log = ns.LogView.Create(page.Content)
    ns.RequestList.onChange = RefreshPage
    CreateSubTabs()

    -- Under the inset, where Guild Info has its buttons: a hint, with what
    -- the mail costs, and the button to mail the bank character; or the
    -- request list's or the log's filters.
    page.Send = ns.MailToBank.CreateButton(page)
    page.Send:SetPoint("RIGHT", page.Content, "BOTTOMRIGHT", 0, -15)
    page.Hint = page:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    page.Hint:SetPoint("LEFT", page.Content, "BOTTOMLEFT", 4, -15)
    page.Hint:SetPoint("RIGHT", page.Send, "LEFT", -8, 0)
    page.Hint:SetJustifyH("LEFT")
    GuildTab.UpdateHint()
    page.OnlyOpen = FilterCheck(L["Only open requests"], onlyOpen, function(checked)
        onlyOpen = checked
    end)
    page.OnlyOpen:SetPoint("LEFT", page.Content, "BOTTOMLEFT", 0, -15)
    page.OnlyMine = FilterCheck(L["Only mine"], onlyMine, function(checked)
        onlyMine = checked
    end)
    page.OnlyMine:SetPoint("LEFT", page.OnlyOpen.Label, "RIGHT", 16, 0)
    -- On the right, the request list's buttons acting on several requests
    -- at once (RequestList.BulkState).
    page.DeleteRejected = BulkButton("deleteRejected", L["Delete my rejected"])
    page.DeleteRejected:SetPoint("RIGHT", page.Content, "BOTTOMRIGHT", 0, -15)
    page.RejectShort = BulkButton("rejectShort", L["Reject short of stock"])
    page.RejectShort:SetPoint("RIGHT", page.DeleteRejected, "LEFT", -6, 0)
    -- The log's: items and money, the bank characters' and the vault's.
    page.LogFilters = {}
    for index, filter in ipairs({
        { "items", L["Items"] }, { "money", L["Money"] }, { "banks", L["Bank characters"] }, { "vault", L["Guild vault"] },
    }) do
        local check = FilterCheck(filter[2], logFilters[filter[1]], function(checked)
            logFilters[filter[1]] = checked
        end)
        if index == 1 then
            check:SetPoint("LEFT", page.Content, "BOTTOMLEFT", 0, -15)
        else
            check:SetPoint("LEFT", page.LogFilters[index - 1].Label, "RIGHT", 16, 0)
        end
        page.LogFilters[index] = check
    end
    page:Hide()
end

-- The tab ---------------------------------------------------------------------------

-- The notification mark (GuildTab.NewMark): while requests wait for us, as
-- a bank character, or ours are rejected (until we delete them, or for a
-- week) or accepted (until we point at them in the list)
-- (RequestList.ForMe). On our tab, and on the micro menu's button that
-- opens the guild window.
function UpdateBadge()
    local shown = ns.RequestList.ForMe() > 0
    if tab then
        tab.Badge:SetShown(shown)
    end
    if microMark then
        microMark:SetShown(shown)
    end
end

-- The mark on the micro menu's Guild & Communities button, as the game
-- shows its own there (unread messages, invitations): of its template, on
-- a frame of our own, which the game's updates leave alone. When both
-- show, they are one.
local function CreateMicroMark()
    if GuildMicroButton then
        microMark = CreateFrame("Frame", nil, GuildMicroButton, "MainMenuBarMicroButtonNotificationTemplate")
        microMark:Hide()
    end
end

-- What the Requests subtab counts and the marks of both tabs, again, the
-- list left as it is (RequestList: a notice seen by pointing at its row).
function GuildTab.UpdateMarks()
    if page and page:IsShown() then
        UpdateSubTabs()
    end
    UpdateBadge()
end

-- Runs after Blizzard lays out its tabs. Ours goes under the lowest one
-- (or another addon's), and only while Guild Info shows: on the guild, in
-- the views with tabs.
local function Update()
    local last
    for _, key in ipairs(BLIZZARD_TABS) do
        local other = communities[key]
        if other and other:IsShown() then
            last = other
        end
    end
    local guildInfo = communities.GuildInfoTab
    local show = last ~= nil and guildInfo ~= nil and guildInfo:IsShown()
    tab:SetShown(show)
    if show then
        tab:ClearAllPoints()
        tab:SetPoint("TOPLEFT", TabAbove() or last, "BOTTOMLEFT", 0, -TAB_GAP)
    else
        HidePage(true)
    end
end

local function Setup()
    communities = CommunitiesFrame
    if tab or not (communities and communities.UpdateCommunitiesTabs and communities.CommunitiesList) then
        return
    end
    CreatePage()
    tab = CreateFrame("CheckButton", "GuildBankAltsGuildTab", communities, "RightSideTabTemplate")
    tab:SetFrameLevel(TAB_LEVEL)
    tab.Icon:SetTexture(ICON)
    tab.tooltip = L["Guild Bank"]
    tab.Badge = GuildTab.NewMark(tab)
    -- After the template's own click (its sound, and marking itself).
    tab:HookScript("OnClick", ShowPage)
    tab:Hide()
    table.insert(Panels(), { id = ID, order = ORDER, tab = tab, Close = Close })
    hooksecurefunc(communities, "UpdateCommunitiesTabs", Update)
    -- One of Blizzard's tabs was clicked (or the window changed its view).
    hooksecurefunc(communities, "SetDisplayMode", function()
        HidePage(false)
    end)
    -- A secure hook of the window's own OnHide (its XML calls the method by
    -- name), never HookScript: a hooked script runs in the same execution
    -- as the scripts of the window's children that follow it, and taints
    -- them (the roster's rows, from which the game then refuses to change a
    -- member's notes or rank).
    if type(communities.OnHide) == "function" then
        hooksecurefunc(communities, "OnHide", function()
            HidePage(true)
        end)
    end
    -- The bank characters' Prepare and Mail buttons follow the bags, the
    -- bank, the mailbox and the mail being written (Prepare.lua).
    ns.On("PrepareChanged", function()
        if page:IsShown() and SUBTABS[selected] == "requests" then
            ns.RequestList.Show(page.Requests, onlyOpen, onlyMine)
        end
    end)
    Update()
    UpdateBadge()
end

function GuildTab.Init()
    -- The micro menu's mark from the start; the tab once the guild window
    -- is loaded (when first opened).
    CreateMicroMark()
    local function Refresh()
        ns.Debounce("GuildTabRefresh", 0.3, function()
            UpdateBadge()
            RefreshPage()
        end)
    end
    ns.On("DataChanged", Refresh)
    ns.On("RosterUpdated", Refresh)
    UpdateBadge()
    EventUtil.ContinueOnAddOnLoaded("Blizzard_Communities", Setup)
end
