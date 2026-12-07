-- WoW Forever Blacklist
-- Slash command: /blacklist (alias /bl). See README.md for usage and for what is
-- and is not known about the Forever API each feature relies on.
--
-- Player model (WoW: Forever): a player is a first name + last name. There are
-- no realms, and no way to read another player's ruleset.

local ADDON = "WoWForeverBlacklist"
local PREFIX = "|cffff4040[Blacklist]|r "
local DB_VERSION = 3

local db            -- saved: db.entries[key] = { first, last, reason, added }
local warned = {}   -- keys already warned about while still in the group

local function Print(msg)
    print(PREFIX .. msg)
end

local function Trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- "ada" -> "Ada". Display only; comparisons are case-insensitive.
local function Capitalize(s)
    return (s:gsub("^%l", string.upper))
end

local function MakeKey(first, last)
    return (first .. " " .. last):lower()
end

local function FullName(e)
    return e.first .. " " .. e.last
end

-- Parse "First Last reason words". Returns first, last, reason, or nil if the
-- first or last name is missing.
local function ParseTarget(input)
    local first, last, tail = Trim(input):match("^(%S+)%s+(%S+)%s*(.*)$")
    if not first then return nil end
    return Capitalize(first), Capitalize(last), tail ~= "" and tail or nil
end

local function EntryLine(e)
    return string.format("%s (added %s)%s", FullName(e), e.added or "?",
        e.reason and (": " .. e.reason) or "")
end

-- Finds the entry for a player by first+last name. Returns entry, key.
local function FindEntry(first, last)
    if not (first and last) then return nil end -- name did not split in two
    local key = MakeKey(first, last)
    if db.entries[key] then return db.entries[key], key end
    return nil
end

-- Adds a player. Returns true if added, false if already listed.
local function AddEntry(first, last, reason)
    local key = MakeKey(first, last)
    local entry = { first = first, last = last, reason = reason,
        added = date("%Y-%m-%d") }
    if FindEntry(first, last) then
        Print(FullName(entry) .. " is already on the blacklist.")
        return false
    end
    db.entries[key] = entry
    Print("Added " .. FullName(entry) .. ".")
    return true
end

local RefreshWindow -- defined with the window code below
local PromptReason  -- likewise

local function Add(input)
    local first, last, reason = ParseTarget(input)
    if not first then return false end
    AddEntry(first, last, reason)
    RefreshWindow()
    return true
end

local function Remove(input)
    local first, last = ParseTarget(input)
    if not first then return false end
    local key = MakeKey(first, last)
    local entry = db.entries[key]
    if entry then
        db.entries[key] = nil
        Print("Removed " .. FullName(entry) .. ".")
        RefreshWindow()
    else
        Print(first .. " " .. last .. " is not on the blacklist.")
    end
    return true
end

-- All entries as an array, sorted by name.
local function SortedEntries()
    local entries = {}
    for _, entry in pairs(db.entries) do
        entries[#entries + 1] = entry
    end
    table.sort(entries, function(a, b)
        return MakeKey(a.first, a.last) < MakeKey(b.first, b.last)
    end)
    return entries
end

local function List()
    local entries = SortedEntries()
    if #entries == 0 then
        Print("The blacklist is empty.")
        return
    end
    Print(#entries .. " blacklisted player(s):")
    for _, e in ipairs(entries) do
        print("  " .. EntryLine(e))
    end
end

-- Splits a name into first, last. Accepts two values (UnitName on Forever:
-- first name, surname) or one combined "First Last" / "First-Last" string.
-- Returns nil if it cannot be split into exactly two parts (such a name never
-- matches an entry).
local function SplitName(first, last)
    if type(first) ~= "string" or first == "" then return nil end
    if type(last) == "string" and last ~= "" then return first, last end
    local a, b = first:match("^(%S+)[%s%-]+(%S+)$")
    return a, b
end

local function UnitFirstLast(unit)
    return SplitName(UnitName(unit))
end

-- Group warnings -------------------------------------------------------------

local JOIN_WINDOW = 10      -- seconds after joining in which a scan counts as "the group I joined"
local inGroup = false
local joinedAt = 0

-- Posts one line to group chat for a listed player. Only used when the user has
-- turned announcing on, since everyone in the group (that player too) sees it.
local function Announce(e)
    local send = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    local channel = IsInRaid() and "RAID" or "PARTY"
    if LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        channel = "INSTANCE_CHAT"
    end
    local msg = "[Blacklist] " .. FullName(e) .. " is on my blacklist"
    if e.reason then msg = msg .. ": " .. e.reason end
    msg = msg:gsub("|", "/") -- a stray "|" makes the client reject the message
    if #msg > 255 then -- chat limit in bytes; do not cut a UTF-8 character in half
        local cut = 255
        while cut > 0 and msg:byte(cut + 1) >= 128 and msg:byte(cut + 1) < 192 do
            cut = cut - 1
        end
        msg = msg:sub(1, cut)
    end
    local ok = pcall(send, msg, channel)
    if not ok then Print("Could not post to group chat.") end
end

-- Sound plus large on-screen text. On unless turned off; every call is guarded
-- because none of these are confirmed on Forever.
local function Alert(text)
    if db.alerts == false then return end
    pcall(function() PlaySound((SOUNDKIT and SOUNDKIT.RAID_WARNING) or 8959, "Master") end)
    local shown = pcall(function()
        RaidNotice_AddMessage(RaidWarningFrame, text, ChatTypeInfo["RAID_WARNING"])
    end)
    if not shown then
        pcall(function() UIErrorsFrame:AddMessage(text, 1, 0.2, 0.2) end)
    end
end

local function CheckGroup()
    if not IsInGroup() then
        wipe(warned)
        inGroup = false
        return
    end
    if not inGroup then
        inGroup = true
        joinedAt = GetTime()
    end
    local prefix = IsInRaid() and "raid" or "party"
    local present, new = {}, {}
    for i = 1, GetNumGroupMembers() do
        local unit = prefix .. i
        if UnitExists(unit) and not UnitIsUnit(unit, "player") then
            local first, last = UnitFirstLast(unit)
            local entry, key = FindEntry(first, last)
            if entry and not present[key] then
                present[key] = true
                if not warned[key] then
                    warned[key] = true
                    new[#new + 1] = entry
                end
            end
        end
    end
    -- Forget players who left, so they are warned about again if they rejoin.
    for key in pairs(warned) do
        if not present[key] then warned[key] = nil end
    end
    if #new == 0 then return end
    local names = {}
    for _, e in ipairs(new) do names[#names + 1] = FullName(e) end
    Alert("Blacklisted: " .. table.concat(names, ", "))
    -- One message naming every listed member found in this scan.
    if GetTime() - joinedAt < JOIN_WINDOW then
        Print("WARNING: you joined a group with " .. #new .. " blacklisted player(s):")
    else
        Print("WARNING: " .. #new .. " blacklisted player(s) joined your group:")
    end
    for _, e in ipairs(new) do
        print("  " .. EntryLine(e))
        if db.announce then Announce(e) end
    end
end

-- Group applicants -----------------------------------------------------------
-- C_LFGList.GetApplicants / GetApplicantInfo / GetApplicantMemberInfo exist in
-- the Forever client but their signatures are undocumented there, so every call
-- is wrapped in pcall and the retail shapes are checked rather than assumed.

local warnedApplicants = {} -- "<applicantID>|<key>" already warned about

local function ApplicantMemberCount(id)
    local ok, a, _, _, d = pcall(C_LFGList.GetApplicantInfo, id)
    if ok then
        if type(a) == "table" and type(a.numMembers) == "number" then return a.numMembers end
        if type(d) == "number" then return d end -- older multi-return form
    end
    return 1
end

local function CheckApplicants()
    if not (C_LFGList and C_LFGList.GetApplicants and C_LFGList.GetApplicantMemberInfo) then
        return
    end
    local ok, ids = pcall(C_LFGList.GetApplicants)
    if not ok or type(ids) ~= "table" then return end
    local seen = {}
    for _, id in ipairs(ids) do
        for i = 1, ApplicantMemberCount(id) do
            local okm, name = pcall(C_LFGList.GetApplicantMemberInfo, id, i)
            local first, last = SplitName(okm and name or nil)
            local entry, key = nil, nil
            if first then entry, key = FindEntry(first, last) end
            if entry then
                local wkey = id .. "|" .. key
                seen[wkey] = true
                if not warnedApplicants[wkey] then
                    warnedApplicants[wkey] = true
                    Alert("Blacklisted applicant: " .. FullName(entry))
                    Print("WARNING: blacklisted player " .. FullName(entry) ..
                        " has applied to your group. Entry: " .. EntryLine(entry))
                end
            end
        end
    end
    -- Forget applicants no longer listed (applicant IDs are not reused).
    for wkey in pairs(warnedApplicants) do
        if not seen[wkey] then warnedApplicants[wkey] = nil end
    end
end

-- Right-click menu -----------------------------------------------------------
-- Uses Menu.ModifyMenu (present on Forever per ForeverPlusPlus's in-game /dump).
-- Which MENU_UNIT_* tags Forever fires is NOT established, so a retail-style
-- list is registered; tags that never fire are harmless.

local MENU_TAGS = {
    "MENU_UNIT_PLAYER", "MENU_UNIT_PARTY", "MENU_UNIT_RAID_PLAYER", "MENU_UNIT_RAID",
    "MENU_UNIT_FRIEND", "MENU_UNIT_FRIEND_OFFLINE", "MENU_UNIT_TARGET", "MENU_UNIT_FOCUS",
    "MENU_UNIT_ENEMY_PLAYER", "MENU_UNIT_OTHERPLAYER", "MENU_UNIT_GUILD",
    "MENU_UNIT_GUILD_OFFLINE", "MENU_UNIT_CHAT_ROSTER", "MENU_UNIT_COMMUNITIES_GUILD_MEMBER",
    "MENU_UNIT_COMMUNITIES_MEMBER",
}

-- First, last of the player a menu was opened on, or nil if
-- unknown/self/not a player. Prefers the unit token; falls back to a name that
-- splits by itself.
local function MenuPlayer(ctx)
    if type(ctx) ~= "table" then return nil end
    local first, last
    if ctx.unit and UnitExists(ctx.unit) then
        if UnitIsUnit(ctx.unit, "player") or not UnitIsPlayer(ctx.unit) then return nil end
        first, last = UnitFirstLast(ctx.unit)
    elseif type(ctx.name) == "string" then
        first, last = SplitName(ctx.name)
        local mf, ml = UnitFirstLast("player")
        if first and mf and MakeKey(first, last) == MakeKey(mf, ml) then return nil end
    end
    if not first then return nil end
    return Capitalize(first), Capitalize(last)
end

local function OnUnitMenu(_, root, ctx)
    if not db or type(root) ~= "table" or not root.CreateButton then return end
    local first, last = MenuPlayer(ctx)
    if not first or FindEntry(first, last) then return end
    if root.CreateDivider then root:CreateDivider() end
    root:CreateButton("Add to blacklist", function()
        PromptReason(first, last)
    end)
end

local function SetupMenu()
    if not (Menu and Menu.ModifyMenu) then
        Print("Right-click menu is unavailable in this client; use /blacklist add instead.")
        return
    end
    for _, tag in ipairs(MENU_TAGS) do
        pcall(Menu.ModifyMenu, tag, function(...)
            -- A menu callback must never break the game's own menu.
            pcall(OnUnitMenu, ...)
        end)
    end
end

-- Window ---------------------------------------------------------------------
-- Built from the game's stock templates (BasicFrameTemplateWithInset,
-- UIPanelButtonTemplate, InputBoxTemplate, spellbook page-arrow art), each
-- created through pcall so a template missing in Forever falls back to a plainer
-- look instead of erroring. See README for the sources and confidence.

-- CreateFrame with a template, or nil if the template does not exist.
local function TryTemplate(kind, parent, template)
    local ok, f = pcall(CreateFrame, kind, nil, parent, template)
    if ok and f then return f end
end

local ROWS, ROW_H = 10, 24
local window, offset = nil, 0
local search = "" -- lowercase filter typed in the window
local rows = {}

local function MakeButton(parent, label, w, h, onClick)
    local ok, b = pcall(CreateFrame, "Button", nil, parent, "UIPanelButtonTemplate")
    if not ok or not b then
        b = CreateFrame("Button", nil, parent)
        local t = b:CreateTexture(nil, "BACKGROUND")
        t:SetAllPoints()
        t:SetColorTexture(0.25, 0.25, 0.25, 0.9)
        b:SetFontString(b:CreateFontString(nil, "OVERLAY", "GameFontNormal"))
        b:GetFontString():SetPoint("CENTER")
    end
    b:SetSize(w, h)
    b:SetText(label)
    b:SetScript("OnClick", onClick)
    return b
end

local function CommitReason(box)
    if not box.edited then return end
    box.edited = false
    local e = box.entry
    if not e then return end
    local text = Trim(box:GetText())
    e.reason = text ~= "" and text or nil
end

local function MakeRow(parent, i)
    local row = CreateFrame("Frame", nil, parent)
    row:SetSize(612, ROW_H)
    row:SetPoint("TOPLEFT", 14, -72 - (i - 1) * ROW_H)

    if i % 2 == 1 then
        local stripe = row:CreateTexture(nil, "BACKGROUND")
        stripe:SetPoint("TOPLEFT", -4, 0)
        stripe:SetPoint("BOTTOMRIGHT", 2, 0)
        stripe:SetColorTexture(1, 1, 1, 0.06)
    end

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.name:SetPoint("LEFT", 0, 0)
    row.name:SetWidth(172)
    row.name:SetWordWrap(false)
    row.name:SetJustifyH("LEFT")

    row.date = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.date:SetPoint("LEFT", 180, 0)
    row.date:SetWidth(72)
    row.date:SetJustifyH("LEFT")

    local box = TryTemplate("EditBox", row, "InputBoxTemplate")
    if box then
        box:SetPoint("LEFT", 266, 0)
        box:SetSize(270, ROW_H - 4)
    else
        box = CreateFrame("EditBox", nil, row)
        box:SetPoint("LEFT", 262, 0)
        box:SetSize(276, ROW_H - 4)
        local bg = box:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(1, 1, 1, 0.08)
    end
    box:SetFontObject(GameFontHighlight)
    box:SetAutoFocus(false)
    box:SetTextInsets(4, 4, 0, 0)
    box:SetScript("OnTextChanged", function(self, userInput)
        if userInput then self.edited = true end
    end)
    box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    box:SetScript("OnEscapePressed", function(self)
        self.edited = false
        self:SetText(self.entry and self.entry.reason or "")
        self:SetCursorPosition(0)
        self:ClearFocus()
    end)
    box:SetScript("OnEditFocusLost", CommitReason)
    row.reason = box

    row.remove = MakeButton(row, "Remove", 64, ROW_H - 2, function(self)
        local e = row.entry
        if not e then return end
        if not self.confirm then
            self.confirm = true
            self:SetText("Sure?")
            return
        end
        db.entries[MakeKey(e.first, e.last)] = nil
        Print("Removed " .. FullName(e) .. ".")
        RefreshWindow()
    end)
    row.remove:SetPoint("LEFT", 546, 0)
    return row
end

RefreshWindow = function()
    if not window or not window:IsShown() then return end
    for _, row in ipairs(rows) do
        if row.reason:HasFocus() then row.reason:ClearFocus() end -- saves a pending edit
    end
    local entries = SortedEntries()
    if search ~= "" then
        local found = {}
        for _, e in ipairs(entries) do
            local text = (FullName(e) .. " " .. (e.reason or "")):lower()
            if text:find(search, 1, true) then found[#found + 1] = e end
        end
        entries = found
    end
    local n = #entries
    offset = math.max(0, math.min(offset, n - ROWS))
    for i, row in ipairs(rows) do
        local e = entries[offset + i]
        row.entry, row.reason.entry = e, e
        row.remove.confirm = false
        row.remove:SetText("Remove")
        if e then
            row.name:SetText(FullName(e))
            row.date:SetText(e.added or "?")
            row.reason.edited = false
            row.reason:SetText(e.reason or "")
            row.reason:SetCursorPosition(0)
            row:Show()
        else
            row:Hide()
        end
    end
    window.empty:SetText(search == "" and "The blacklist is empty." or "No matches.")
    window.empty:SetShown(n == 0)
    if n == 0 then
        window.count:SetText("")
    else
        window.count:SetText(string.format("%d-%d of %d", offset + 1, math.min(offset + ROWS, n), n))
    end
end

local function Scroll(delta)
    offset = math.max(0, offset + delta)
    RefreshWindow()
end

-- Standard-looking frame: BasicFrameTemplateWithInset (title bar, close button,
-- inset panel), else BasicFrameTemplate, else a plain tooltip-style backdrop.
local function MakeFrame()
    for _, template in ipairs({ "BasicFrameTemplateWithInset", "BasicFrameTemplate" }) do
        local ok, f = pcall(CreateFrame, "Frame", "WoWForeverBlacklistFrame", UIParent, template)
        if ok and f then return f, true end
    end
    local ok, f = pcall(CreateFrame, "Frame", "WoWForeverBlacklistFrame", UIParent, "BackdropTemplate")
    if not ok or not f then f = CreateFrame("Frame", "WoWForeverBlacklistFrame", UIParent) end
    if f.SetBackdrop then
        f:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 11, right = 12, top = 12, bottom = 11 },
        })
    else
        local bg = f:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0, 0, 0, 0.88)
    end
    return f, false
end

local function SetWindowTitle(f, text)
    local t = f.TitleText or (f.TitleContainer and f.TitleContainer.TitleText)
    if not t then
        t = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        t:SetPoint("TOP", 0, -6)
    end
    t:SetText(text)
end

-- Paging arrow using the spellbook's previous/next page art ("Prev" or "Next").
local function MakePageButton(parent, which, onClick)
    local art = "Interface\\Buttons\\UI-SpellbookIcon-" .. which .. "Page-"
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(24, 24)
    b:SetNormalTexture(art .. "Up")
    b:SetPushedTexture(art .. "Down")
    b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    b:SetScript("OnClick", onClick)
    return b
end

-- Export / import ------------------------------------------------------------
-- One entry per line: First Last;YYYY-MM-DD;reason

local function ExportText()
    local lines = {}
    for _, e in ipairs(SortedEntries()) do
        local reason = (e.reason or ""):gsub("[\r\n]", " ")
        lines[#lines + 1] = FullName(e) .. ";" .. (e.added or "") .. ";" .. reason
    end
    return table.concat(lines, "\n")
end

-- Adds listed players from exported text. Never changes an existing entry.
local function ImportText(text)
    local added, skipped, bad = 0, 0, 0
    for line in text:gmatch("[^\r\n]+") do
        line = Trim(line)
        local name, when, reason = line:match("^([^;]+);([^;]*);(.*)$")
        local first, last = (name or ""):match("^%s*([^%s|]+)%s+([^%s|]+)%s*$")
        if first then
            first, last = ParseTarget(first .. " " .. last)
        end
        if not first then
            if line ~= "" then bad = bad + 1 end
        elseif FindEntry(first, last) then
            skipped = skipped + 1
        else
            reason = Trim((reason:gsub("|", "/")))
            if not when:match("^%d%d%d%d%-%d%d%-%d%d$") then when = date("%Y-%m-%d") end
            db.entries[MakeKey(first, last)] = { first = first, last = last,
                added = when, reason = reason ~= "" and reason or nil }
            added = added + 1
        end
    end
    Print(string.format("Imported %d, already listed %d, unreadable lines %d.", added, skipped, bad))
    RefreshWindow()
end

local transfer

local function ShowTransfer(importing)
    if not transfer then
        local f = TryTemplate("Frame", UIParent, "BackdropTemplate") or CreateFrame("Frame", nil, UIParent)
        f:SetSize(440, 300)
        f:SetPoint("CENTER")
        f:SetFrameStrata("FULLSCREEN_DIALOG")
        f:EnableMouse(true)
        local bg = f:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0, 0, 0, 0.95)
        f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        f.title:SetPoint("TOP", 0, -10)

        local scroll = TryTemplate("ScrollFrame", f, "UIPanelScrollFrameTemplate")
            or CreateFrame("ScrollFrame", nil, f)
        scroll:SetPoint("TOPLEFT", 12, -32)
        scroll:SetPoint("BOTTOMRIGHT", -32, 44)
        local box = CreateFrame("EditBox", nil, scroll)
        box:SetMultiLine(true)
        box:SetMaxLetters(0)
        box:SetAutoFocus(false)
        box:SetFontObject(ChatFontNormal)
        box:SetSize(390, 220)
        box:SetScript("OnEscapePressed", function() f:Hide() end)
        scroll:SetScrollChild(box)
        scroll:EnableMouse(true)
        scroll:SetScript("OnMouseDown", function() box:SetFocus() end)
        f.box = box

        f.ok = MakeButton(f, "Import", 80, 22, function()
            ImportText(box:GetText())
            f:Hide()
        end)
        f.ok:SetPoint("BOTTOMLEFT", 12, 12)
        MakeButton(f, "Close", 80, 22, function() f:Hide() end):SetPoint("BOTTOMRIGHT", -12, 12)
        transfer = f
    end
    transfer.title:SetText(importing and "Paste a list (Ctrl+V), then Import" or "Press Ctrl+C to copy")
    transfer.ok:SetShown(importing)
    transfer:Show()
    transfer.box:SetText(importing and "" or ExportText())
    transfer.box:SetFocus()
    if not importing then transfer.box:HighlightText() end
end

-- Gear button in the title bar that opens a small settings panel beside the
-- window. Templates and the backdrop are optional, as elsewhere.
local function MakeSettings(f)
    local panel = TryTemplate("Frame", f, "BackdropTemplate") or CreateFrame("Frame", nil, f)
    panel:SetSize(200, 104)
    panel:SetPoint("TOPLEFT", f, "TOPRIGHT", 2, 0)
    panel:EnableMouse(true)
    local bg = panel:CreateTexture(nil, "BACKGROUND")
    bg:SetPoint("TOPLEFT", 3, -3)
    bg:SetPoint("BOTTOMRIGHT", -3, 3)
    bg:SetColorTexture(0, 0, 0, 0.88)
    if panel.SetBackdrop then
        panel:SetBackdrop({ edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 16 })
    end
    panel:Hide()

    local function MakeCheck(y, text, onClick)
        local check = TryTemplate("CheckButton", panel, "UICheckButtonTemplate")
        if not check then
            check = CreateFrame("CheckButton", nil, panel)
            check:SetNormalTexture("Interface\\Buttons\\UI-CheckBox-Up")
            check:SetCheckedTexture("Interface\\Buttons\\UI-CheckBox-Check")
        end
        check:SetSize(26, 26)
        check:SetPoint("TOPLEFT", 8, y)
        check:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
        local label = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("LEFT", check, "RIGHT", 4, 0)
        label:SetText(text)
        return check
    end
    f.announce = MakeCheck(-8, "Post to party/raid chat", function(on) db.announce = on end)
    f.alerts = MakeCheck(-36, "Sound and screen alert", function(on) db.alerts = on end)
    MakeButton(panel, "Export", 84, 22, function() ShowTransfer(false) end):SetPoint("BOTTOMLEFT", 10, 10)
    MakeButton(panel, "Import", 84, 22, function() ShowTransfer(true) end):SetPoint("BOTTOMRIGHT", -10, 10)
    panel:SetScript("OnShow", function()
        f.announce:SetChecked(db.announce and true or false)
        f.alerts:SetChecked(db.alerts ~= false)
    end)

    -- A title-bar button just left of the close X.
    local gear = MakeButton(f, "", 22, 20, function() panel:SetShown(not panel:IsShown()) end)
    local icon = gear:CreateTexture(nil, "OVERLAY")
    icon:SetSize(14, 14)
    icon:SetPoint("CENTER")
    icon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
    if f.CloseButton then
        gear:SetPoint("RIGHT", f.CloseButton, "LEFT", -1, 0)
        gear:SetFrameLevel(f.CloseButton:GetFrameLevel()) -- above the title bar art
    else
        gear:SetPoint("TOPRIGHT", -30, -2)
        gear:SetFrameLevel(f:GetFrameLevel() + 10)
    end
end

-- A one-line input box, stock template if available.
local function MakeInput(parent, width)
    local box = TryTemplate("EditBox", parent, "InputBoxTemplate")
    if not box then
        box = CreateFrame("EditBox", nil, parent)
        box:SetFontObject(ChatFontNormal)
        local bg = box:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(1, 1, 1, 0.08)
    end
    box:SetSize(width, 20)
    box:SetAutoFocus(false)
    box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return box
end

-- Small box asking for a reason before a right-click add. Enter or Add saves
-- (an empty reason is fine); Cancel, the X or Escape adds nobody.
local prompt

PromptReason = function(first, last)
    if not prompt then
        local f = TryTemplate("Frame", UIParent, "BasicFrameTemplate")
        local templated = f ~= nil
        if not f then
            f = CreateFrame("Frame", nil, UIParent)
            local bg = f:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints()
            bg:SetColorTexture(0, 0, 0, 0.95)
        end
        f:SetSize(340, 112)
        f:SetPoint("CENTER", 0, 120)
        f:SetFrameStrata("FULLSCREEN_DIALOG")
        f:EnableMouse(true)
        f.who = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        f.who:SetPoint("TOP", 0, templated and -32 or -12)
        f.box = MakeInput(f, 300)
        f.box:SetPoint("TOP", 0, -52)
        f.box:SetMaxLetters(200)
        local function Submit()
            local why = Trim(f.box:GetText())
            f:Hide()
            AddEntry(f.first, f.last, why ~= "" and why or nil)
            RefreshWindow()
        end
        f.box:SetScript("OnEnterPressed", Submit)
        f.box:SetScript("OnEscapePressed", function() f:Hide() end)
        MakeButton(f, "Add", 80, 22, Submit):SetPoint("BOTTOMRIGHT", f, "BOTTOM", -4, 10)
        MakeButton(f, "Cancel", 80, 22, function() f:Hide() end):SetPoint("BOTTOMLEFT", f, "BOTTOM", 4, 10)
        prompt = f
    end
    prompt.first, prompt.last = first, last
    prompt.who:SetText("Reason for " .. first .. " " .. last)
    prompt.box:SetText("")
    prompt:Show()
    prompt.box:SetFocus()
end

local function MakeLabel(parent, text, x, point, y)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint(point, x, y)
    fs:SetText(text)
end

local function MakeSearchAndAdd(f)
    MakeLabel(f, "Search", 14, "TOPLEFT", -33)
    local find = MakeInput(f, 200)
    find:SetPoint("TOPLEFT", 66, -28)
    find:SetScript("OnTextChanged", function(self)
        search = Trim(self:GetText()):lower()
        offset = 0
        RefreshWindow()
    end)

    MakeLabel(f, "Name", 14, "BOTTOMLEFT", 38)
    local name = MakeInput(f, 150)
    name:SetPoint("BOTTOMLEFT", 58, 32)
    MakeLabel(f, "Reason", 220, "BOTTOMLEFT", 38)
    local reason = MakeInput(f, 278)
    reason:SetPoint("BOTTOMLEFT", 272, 32)

    local function Submit()
        local first, last = name:GetText():match("^%s*(%S+)%s+(%S+)%s*$")
        if not first then
            Print("Enter a first and last name.")
            return
        end
        first, last = ParseTarget(first .. " " .. last)
        if not first then return end
        local why = Trim(reason:GetText())
        if AddEntry(first, last, why ~= "" and why or nil) then
            name:SetText("")
            reason:SetText("")
            RefreshWindow()
        end
    end
    name:SetScript("OnEnterPressed", Submit)
    reason:SetScript("OnEnterPressed", Submit)
    MakeButton(f, "Add", 64, 22, Submit):SetPoint("BOTTOMLEFT", 562, 31)
end

local function CreateWindow()
    local f, templated = MakeFrame()
    f:SetSize(640, 380)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:EnableMouseWheel(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    f:SetScript("OnMouseWheel", function(_, delta) Scroll(-delta) end)
    f:SetScript("OnShow", RefreshWindow)
    f:SetScript("OnHide", function() -- save a pending edit when closed
        for _, row in ipairs(rows) do
            if row.reason:HasFocus() then row.reason:ClearFocus() end
        end
    end)
    f:Hide()

    SetWindowTitle(f, "Forever Blacklisted")

    for _, h in ipairs({ { "Name", 14 }, { "Added", 194 }, { "Reason", 276 } }) do
        local fs = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("TOPLEFT", h[2], -56)
        fs:SetText(h[1])
    end

    f.empty = f:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    f.empty:SetPoint("TOP", 0, -124)
    f.empty:SetText("The blacklist is empty.")

    f.count = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.count:SetPoint("BOTTOM", 0, 11)

    local divider = f:CreateTexture(nil, "ARTWORK")
    divider:SetPoint("BOTTOMLEFT", 12, 60)
    divider:SetPoint("BOTTOMRIGHT", -12, 60)
    divider:SetHeight(1)
    divider:SetColorTexture(1, 0.82, 0, 0.3)

    MakePageButton(f, "Prev", function() Scroll(-ROWS) end):SetPoint("BOTTOM", -56, 5)
    MakePageButton(f, "Next", function() Scroll(ROWS) end):SetPoint("BOTTOM", 56, 5)
    -- The template supplies a title-bar close button; add one only without it.
    if not (templated and (f.CloseButton or _G["WoWForeverBlacklistFrameCloseButton"])) then
        local close = TryTemplate("Button", f, "UIPanelCloseButton")
        if close then
            close:SetPoint("TOPRIGHT", -2, -2)
            close:SetScript("OnClick", function() f:Hide() end)
        else
            MakeButton(f, "Close", 70, 22, function() f:Hide() end):SetPoint("BOTTOMRIGHT", -12, 6)
        end
    end

    MakeSettings(f)
    MakeSearchAndAdd(f)

    window = f
    for i = 1, ROWS do rows[i] = MakeRow(f, i) end
    if UISpecialFrames then table.insert(UISpecialFrames, "WoWForeverBlacklistFrame") end
end

local function ToggleWindow()
    if not window then CreateWindow() end
    if window:IsShown() then
        window:Hide()
    else
        window:Show()
    end
end

local function PrintHelp()
    Print("Usage:")
    print("  /blacklist add <First> <Last> [reason]")
    print("  /blacklist remove <First> <Last>")
    print("  /blacklist list")
    print("  /blacklist show")
    print("  /blacklist announce on|off")
    print("  /blacklist alerts on|off")
    print("  /blacklist export")
    print("  /blacklist import")
end

SLASH_WOWFOREVERBLACKLIST1 = "/blacklist"
SLASH_WOWFOREVERBLACKLIST2 = "/bl"
SlashCmdList["WOWFOREVERBLACKLIST"] = function(msg)
    if not db then return end
    local cmd, rest = msg:match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "add" then
        if not Add(rest) then PrintHelp() end
    elseif cmd == "remove" or cmd == "del" then
        if not Remove(rest) then PrintHelp() end
    elseif cmd == "list" then
        List()
    elseif cmd == "announce" then
        rest = rest:lower()
        if rest == "on" or rest == "off" then db.announce = rest == "on" end
        if window then window.announce:SetChecked(db.announce and true or false) end
        Print("Posting to party/raid chat is " .. (db.announce and "ON." or "OFF."))
    elseif cmd == "alerts" then
        rest = rest:lower()
        if rest == "on" or rest == "off" then db.alerts = rest == "on" end
        if window then window.alerts:SetChecked(db.alerts ~= false) end
        Print("Sound and screen alert is " .. (db.alerts ~= false and "ON." or "OFF."))
    elseif cmd == "export" then
        ShowTransfer(false)
    elseif cmd == "import" then
        ShowTransfer(true)
    elseif cmd == "show" then
        ToggleWindow()
    else
        PrintHelp()
    end
end

-- Saved data is never thrown away. Anything not in the current shape is copied
-- over where possible, and the original is kept under .backup. Data from a newer
-- version is left as it is.
local function LoadDB(saved)
    if type(saved) ~= "table" then
        return { version = DB_VERSION, entries = {} }
    end
    if type(saved.entries) == "table" and type(saved.version) == "number"
        and saved.version >= DB_VERSION then
        return saved
    end
    local new = { version = DB_VERSION, entries = {}, backup = saved }
    if type(saved.entries) == "table" then
        for _, e in pairs(saved.entries) do
            if type(e) == "table" and type(e.first) == "string" and type(e.last) == "string" then
                new.entries[MakeKey(e.first, e.last)] =
                    { first = e.first, last = e.last, reason = e.reason, added = e.added }
            end
        end
    end
    return new
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
-- Registering an event the client does not know throws, so guard these two.
pcall(frame.RegisterEvent, frame, "LFG_LIST_APPLICANT_LIST_UPDATED")
pcall(frame.RegisterEvent, frame, "LFG_LIST_APPLICANT_UPDATED")
frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        WoWForeverBlacklistDB = LoadDB(WoWForeverBlacklistDB)
        db = WoWForeverBlacklistDB
        SetupMenu()
    elseif event == "GROUP_ROSTER_UPDATE" and db then
        CheckGroup()
    elseif db and (event == "LFG_LIST_APPLICANT_LIST_UPDATED" or event == "LFG_LIST_APPLICANT_UPDATED") then
        CheckApplicants()
    end
end)
