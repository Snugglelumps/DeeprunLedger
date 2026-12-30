-- Deeprun Ledger
-- The treasurer's side: shows who paid what in a date range. Open it with /drl.
-- Ingest.lua records the rows, Verification.lua checks them against the guild bank.
-- Ready.lua picks the one ledger that answers, Leaderboard.lua works out the weekly board.

-- The prefix, settings, transaction IDs and messages come from DeeprunShared.lua
local addon_name, shared = ...


------------------------------------------------------------
-- Settings
------------------------------------------------------------

-- Same number as the sync app's interval. Change both together.
local sync_interval_seconds = 600

-- The eye button beside Blizzard's arrow and X. Theirs are 28 by 28, but the eye's art has more
-- empty space around it, mostly above and below, so it's bigger to come out looking the same.
local eye_button_width = 29
local eye_button_height = 29
local eye_button_up = 0.5

-- tithe_ledger is saved account-wide (see DeeprunLedger.toc):
--   data    one row per deposit:
--     { transactionID = "<time>|<base64>", name = "First Last", time = <seconds>,
--       amount = <gold, in copper, 0 for items>, attachment = {} or { { item_id = 2589, count = 20 } },
--       verified = 0 or 1 }
--   delete  a list of transactionIDs. Those rows stay in data, hidden. Nothing ever comes off the list.
-- Only gold counts. Items aren't tithes anymore, so old item rows count for nothing,
-- but they keep their attachment and new rows keep the field, so the format doesn't change.

-- Every transaction ID in data. A repeated one gets ACKed but not added again.
shared.seen_transaction_ids = {}

-- Every transaction ID with a delete row. Hidden everywhere.
shared.ignore_rows = {}


------------------------------------------------------------
-- Ledger helpers
------------------------------------------------------------

function shared.rebuildIgnoreRows()
    shared.ignore_rows = {}

    for delete_number, transaction_id in ipairs(tithe_ledger.delete) do
        shared.ignore_rows[transaction_id] = true
    end
end




-- Every payment in the range, newest first
local function getPaymentsInRange(start_date, end_date)
    local payments = {}

    for row_number, row in ipairs(tithe_ledger.data) do
        if not shared.ignore_rows[row.transactionID] then
            if row.time >= start_date and row.time <= end_date then
                table.insert(payments, row)
            end
        end
    end

    table.sort(payments, function(first, second)
        return first.time > second.time
    end)

    return payments
end


-- Each player's total and payment count, biggest total first
local function getPlayerTotals(payments)
    local totals_by_name = {}
    local player_totals = {}

    for payment_number, row in ipairs(payments) do
        local player_total = totals_by_name[row.name]

        if player_total == nil then
            player_total = { player = row.name, copper = 0, payments = 0 }
            totals_by_name[row.name] = player_total
            table.insert(player_totals, player_total)
        end

        player_total.copper = player_total.copper + row.amount
        player_total.payments = player_total.payments + 1
    end

    table.sort(player_totals, function(first, second)
        return first.copper > second.copper
    end)

    return player_totals
end


------------------------------------------------------------
-- Dates and money
------------------------------------------------------------

-- Reads two date fields. Returns nil if either isn't a date like 2026-11-04,
-- or if the start is after the end.
local function getRangeDates(start_field, end_field)
    local start_year, start_month, start_day = string.match(start_field:GetText(), "^(%d%d%d%d)-(%d%d?)-(%d%d?)$")
    local end_year, end_month, end_day = string.match(end_field:GetText(), "^(%d%d%d%d)-(%d%d?)-(%d%d?)$")

    if start_year == nil or end_year == nil then
        return nil
    end

    local start_date = time({ year = tonumber(start_year), month = tonumber(start_month), day = tonumber(start_day), hour = 0, min = 0, sec = 0 })
    local end_date = time({ year = tonumber(end_year), month = tonumber(end_month), day = tonumber(end_day), hour = 23, min = 59, sec = 59 })

    if start_date > end_date then
        return nil
    end

    return start_date, end_date
end


local function friendlyDate(timestamp)
    return date("%b %d, %I:%M%p", timestamp)
end


local function moneyText(copper)
    if copper == 0 then
        return "0"
    end
    return GetMoneyString(copper)
end


local function timeAgoText(seconds)
    if seconds < 60 * 60 then
        return math.floor(seconds / 60) .. " min ago"
    end

    if seconds < 48 * 60 * 60 then
        return math.floor(seconds / (60 * 60)) .. " hours ago"
    end

    return math.floor(seconds / (24 * 60 * 60)) .. " days ago"
end


------------------------------------------------------------
-- Window pieces, all Blizzard's own art, like FishLog's windows
------------------------------------------------------------

local function makeButton(parent, text, width)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(width, 22)
    button:SetText(text)
    return button
end

-- The range you're looking at stays lit
local function setButtonSelected(button, is_selected)
    if is_selected then
        button:LockHighlight()
    else
        button:UnlockHighlight()
    end
end

-- A sunken box with the Auction House's list background, for a list to sit in
local function makeListBox(parent)
    local list_box = CreateFrame("Frame", nil, parent, "InsetFrameTemplate")

    local art = list_box:CreateTexture(nil, "BACKGROUND", nil, 2)
    art:SetAtlas("auctionhouse-background-index")
    art:SetPoint("TOPLEFT", 3, -3)
    art:SetPoint("BOTTOMRIGHT", -3, 3)

    return list_box
end

-- A list row that glows like the Auction House's when you hover it.
-- A Button, because only buttons draw their HIGHLIGHT layer on hover.
local function makeListRow(parent, row_number)
    local row = CreateFrame("Button", nil, parent)
    row:SetSize(532, 18)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -18 * (row_number - 1))

    local hover = row:CreateTexture(nil, "HIGHLIGHT")
    hover:SetAllPoints()
    hover:SetAtlas("auctionhouse-ui-row-highlight")
    hover:SetBlendMode("ADD")

    row.shade = row:CreateTexture(nil, "BACKGROUND")
    row.shade:SetAllPoints()
    row.shade:SetColorTexture(1, 1, 1, 0.04)

    return row
end

-- A column heading, in gold above its list
local function makeHeading(list_box, text, point, x)
    local heading = list_box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    heading:SetPoint("BOTTOM" .. point, list_box, "TOP" .. point, x, 4)
    heading:SetText(text)
    return heading
end


------------------------------------------------------------
-- The page
--   [Week] [Prev week] [Month] [All]   [start date] to [end date] [Go]
--   Totals:   each player in the range, biggest first (scrolls)
--   Payments: every tithe in the range, newest first (scrolls)
--   The eye in the guild window's top bar switches between this and Personnel
------------------------------------------------------------

local ledger_page = nil     -- the page on the guild window, holding the two below, one at a time
local main_frame = nil      -- Tithes: the ranges, totals and payments
local personnel_frame = nil -- Personnel (Personnel.lua)
local ledger_tab = nil
local switch_button = nil   -- the icon that switches between the two

-- Range controls
local week_button = nil
local month_button = nil
local all_button = nil
local prev_week_button = nil
local start_date_field = nil
local end_date_field = nil
local active_range = "week"   -- "week", "prev_week", "month", "all" or "custom"
local message_label = nil
local sync_label = nil
local status_frame = nil
local status_dots = {}   -- 1 is us, 2 and 3 are the other ledgers

-- Totals list
local totals_scroll_child = nil
local total_rows = {}
local grand_total_label = nil
local totals_message = nil

-- Payments list
local payments_scroll_child = nil
local payment_rows = {}
local payments_message = nil


-- Right-clicking a player sets what they owe (Commands.lua)
local function getTotalRow(row_number)
    local row = total_rows[row_number]

    if row == nil then
        row = makeListRow(totals_scroll_child, row_number)
        row:RegisterForClicks("RightButtonUp")
        row:SetScript("OnClick", function(self)
            shared.showSetTithe(self.player)
        end)

        row.player_label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.player_label:SetPoint("LEFT", row, "LEFT", 8, 0)

        row.payments_label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.payments_label:SetPoint("LEFT", row, "LEFT", 200, 0)

        row.share_label = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.share_label:SetPoint("LEFT", row, "LEFT", 300, 0)

        row.total_label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.total_label:SetPoint("RIGHT", row, "RIGHT", -8, 0)

        total_rows[row_number] = row
    end

    if row_number % 2 == 0 then
        row.shade:Show()
    else
        row.shade:Hide()
    end

    row:Show()
    return row
end


local function updateTotals(player_totals)
    for row_number, row in ipairs(total_rows) do
        row:Hide()
    end

    local range_total = 0
    local payment_count = 0
    for total_number, player_total in ipairs(player_totals) do
        range_total = range_total + player_total.copper
        payment_count = payment_count + player_total.payments
    end

    grand_total_label:SetText(moneyText(range_total) .. " from " .. payment_count .. " payments")

    if #player_totals == 0 then
        totals_message:SetText("Nobody paid in this range")
    else
        totals_message:SetText("")
    end

    for row_number, player_total in ipairs(player_totals) do
        local share = 0
        if range_total > 0 then
            share = math.floor(100 * player_total.copper / range_total + 0.5)
        end

        local row = getTotalRow(row_number)
        row.player = player_total.player
        row.player_label:SetText(player_total.player)
        row.payments_label:SetText(tostring(player_total.payments))
        row.share_label:SetText(share .. "%")
        row.total_label:SetText(moneyText(player_total.copper))
    end

    totals_scroll_child:SetHeight(18 * #player_totals + 4)
end


------------------------------------------------------------
-- Payment details: click a payment to see everything about it
------------------------------------------------------------

local details_frame = nil
local details_fields = {}

-- The fields, in order. Each one's text is a box you can copy from.
local details_labels = {
    "Transaction ID",
    "Player",
    "Sent",
    "Sent (Unix time)",
    "Gold (copper)",
    "Item ID",
    "Item count",
    "Verified",
}


-- A box you can select and copy from, but not change.
-- Typing puts the value straight back. Clicking in selects it all, ready for Ctrl+C.
local function makeCopyField(label_text, top)
    local label = details_frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", details_frame, "TOPLEFT", 72, top - 4)
    label:SetText(label_text)

    local field = CreateFrame("EditBox", nil, details_frame, "InputBoxTemplate")
    field:SetPoint("TOPLEFT", details_frame, "TOPLEFT", 200, top)
    field:SetPoint("TOPRIGHT", details_frame, "TOPRIGHT", -18, top)
    field:SetHeight(20)
    field:SetAutoFocus(false)

    field:SetScript("OnTextChanged", function(self, typed)
        if typed then
            self:SetText(self.value)
            self:HighlightText()
        end
    end)

    field:SetScript("OnEditFocusGained", function(self)
        self:HighlightText()
    end)

    field:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
    end)

    return field
end


-- Blizzard's portrait window, beside the guild window, past the side tabs
local function buildDetailsWindow()
    details_frame = CreateFrame("Frame", "DeeprunPaymentDetailsFrame", main_frame, "PortraitFrameTemplate")
    details_frame:SetSize(480, 46 + 26 * #details_labels)
    details_frame:SetPoint("TOPLEFT", CommunitiesFrame, "TOPRIGHT", 44, 0)
    details_frame:SetTitle("Payment")
    details_frame:SetPortraitToAsset("Interface\\Icons\\INV_Misc_Coin_17")
    details_frame:EnableMouse(true)

    table.insert(UISpecialFrames, "DeeprunPaymentDetailsFrame")

    for field_number, label_text in ipairs(details_labels) do
        details_fields[label_text] = makeCopyField(label_text, -36 - 26 * (field_number - 1))
    end
end


local function setDetail(label_text, value)
    local field = details_fields[label_text]
    field.value = tostring(value)
    field:SetText(field.value)
    field:SetCursorPosition(0)
end


-- Fills the details window with one payment and shows it
local function showPaymentDetails(ledger_row)
    if details_frame == nil then
        buildDetailsWindow()
    end

    -- Only old item rows have an item, and they count for nothing. No item shows as 0.
    local item_id = 0
    local item_count = 0

    if #ledger_row.attachment > 0 then
        item_id = ledger_row.attachment[1].item_id
        item_count = ledger_row.attachment[1].count
    end

    local verified = "No"
    if ledger_row.verified == 1 then
        verified = "Yes"
    end

    setDetail("Transaction ID", ledger_row.transactionID)
    setDetail("Player", ledger_row.name)
    setDetail("Sent", date("%Y-%m-%d %H:%M:%S", ledger_row.time))
    setDetail("Sent (Unix time)", ledger_row.time)
    setDetail("Gold (copper)", ledger_row.amount)
    setDetail("Item ID", item_id)
    setDetail("Item count", item_count)
    setDetail("Verified", verified)

    details_frame:Show()
end


-- a row int he payment list: date, player, gold, verified, with every other row shaded
-- one at a time so they stay aligned. wrote this in python calude translated it lol
-- Clicking one opens its details. Right-clicking asks to delete it.
local function getPaymentRow(row_number)
    local row = payment_rows[row_number]

    if row == nil then
        row = makeListRow(payments_scroll_child, row_number)
        row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        row:SetScript("OnClick", function(self, button)
            if button == "RightButton" then
                StaticPopup_Show("DEEPRUN_DELETE_PAYMENT", self.ledger_row.name,
                    moneyText(self.ledger_row.amount), self.ledger_row)
            else
                showPaymentDetails(self.ledger_row)
            end
        end)

        row.date_label = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.date_label:SetPoint("LEFT", row, "LEFT", 8, 0)

        row.player_label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.player_label:SetPoint("LEFT", row, "LEFT", 130, 0)

        row.gold_label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.gold_label:SetPoint("RIGHT", row, "RIGHT", -110, 0)

        row.verified_label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.verified_label:SetPoint("RIGHT", row, "RIGHT", -60, 0)

        payment_rows[row_number] = row
    end

    if row_number % 2 == 0 then
        row.shade:Show()
    else
        row.shade:Hide()
    end

    row:Show()
    return row
end


local function updatePayments(payments)
    for row_number, row in ipairs(payment_rows) do
        row:Hide()
    end

    if #payments == 0 then
        payments_message:SetText("No payments in this range")
    else
        payments_message:SetText("")
    end

    for row_number, ledger_row in ipairs(payments) do
        local row = getPaymentRow(row_number)
        row.ledger_row = ledger_row
        row.date_label:SetText(friendlyDate(ledger_row.time))
        row.player_label:SetText(ledger_row.name)
        row.gold_label:SetText(moneyText(ledger_row.amount))

        if ledger_row.verified == 1 then
            row.verified_label:SetText("Yes")
            row.verified_label:SetTextColor(0.25, 0.8, 0.4)
        else
            row.verified_label:SetText("No")
            row.verified_label:SetTextColor(1, 0.3, 0.3)
        end
    end

    payments_scroll_child:SetHeight(18 * #payments + 4)
end


local function updateRangeButtons()
    setButtonSelected(week_button, active_range == "week")
    setButtonSelected(month_button, active_range == "month")
    setButtonSelected(all_button, active_range == "all")
    setButtonSelected(prev_week_button, active_range == "prev_week")
end


-- The sync app rewrites deeprun_sync_status every sync, WoW open or not.
-- So at login a running app's status is never older than sync_interval_seconds. It's checked then and kept
-- until the next reload, so a dead app shows red right away and a live one never goes red mid-session.
local sync_is_stale = false

local function checkSyncAtLogin()
    if deeprun_sync_status == nil then
        return
    end

    -- Twice the interval, so a sync that's a few seconds late doesn't trip it
    sync_is_stale = time() - deeprun_sync_status.time > 2 * sync_interval_seconds
end


local function updateSyncStatus()
    if deeprun_sync_status == nil then
        sync_label:SetText("Never synced")
        sync_label:SetTextColor(1, 0.3, 0.3)
        return
    end

    local seconds_since_sync = time() - deeprun_sync_status.time
    local sync_text = "Last synced " .. timeAgoText(seconds_since_sync) .. " · " .. deeprun_sync_status.rows_added .. " rows added"

    if sync_is_stale then
        sync_label:SetText(sync_text .. " · Check that the sync app is running")
        sync_label:SetTextColor(1, 0.3, 0.3)
        return
    end

    sync_label:SetText(sync_text)
    sync_label:SetTextColor(0.5, 0.5, 0.5)
end


------------------------------------------------------------
-- Ledger status dots
------------------------------------------------------------

local green_dot = "Interface\\COMMON\\Indicator-Green"
local yellow_dot = "Interface\\COMMON\\Indicator-Yellow"
local gray_dot = "Interface\\COMMON\\Indicator-Gray"


-- Is this other ledger the one answering? It was the oldest at the last roll call (Ready.lua).
local function isAnsweringLedger(ledger)
    return not shared.isAnswering() and ledger.name == shared.answering_ledger
end


-- Every online ledger sends SBY about every 4 minutes, so 5 minutes of quiet means it's gone
local function isOnline(ledger)
    return GetServerTime() - ledger.last_heard < 300
end


-- Green is the ledger answering right now, yellow is standing by, gray is gone or never heard.
-- Dot 1 is us, so it's green or yellow.
function shared.showLedgerStatus()
    -- RDYs can come in before the guild window has loaded and built the page
    if status_frame == nil then
        return
    end

    if shared.isAnswering() then
        status_dots[1]:SetTexture(green_dot)
    else
        status_dots[1]:SetTexture(yellow_dot)
    end

    for dot_number = 2, 3 do
        local ledger = shared.other_ledgers[dot_number - 1]

        if ledger == nil or not isOnline(ledger) then
            status_dots[dot_number]:SetTexture(gray_dot)
        elseif isAnsweringLedger(ledger) then
            status_dots[dot_number]:SetTexture(green_dot)
        else
            status_dots[dot_number]:SetTexture(yellow_dot)
        end
    end
end


-- How long a ledger's been on, like "2h 14m". One from before the roll call doesn't say.
local function timeOnText(logged_on)
    if logged_on == nil then
        return "old version"
    end

    local minutes = math.floor((GetServerTime() - logged_on) / 60)
    return "on for " .. math.floor(minutes / 60) .. "h " .. minutes % 60 .. "m"
end


-- Who's answering, how long each ledger's been on, and when they last worked it out
local function showStatusTooltip(frame)
    GameTooltip:SetOwner(frame, "ANCHOR_BOTTOMLEFT")
    GameTooltip:SetText("Ledgers")

    if shared.isAnswering() then
        GameTooltip:AddLine("You: " .. timeOnText(shared.logged_on) .. ", answering", 0.25, 0.8, 0.4)
    else
        GameTooltip:AddLine("You: " .. timeOnText(shared.logged_on) .. ", standing by", 1, 0.82, 0)
    end

    for _, ledger in ipairs(shared.other_ledgers) do
        local time_on_text = ledger.name .. ": " .. timeOnText(ledger.logged_on)

        if not isOnline(ledger) then
            GameTooltip:AddLine(ledger.name .. ": gone, last heard " .. date("%I:%M%p", ledger.last_heard), 0.6, 0.6, 0.6)
        elseif isAnsweringLedger(ledger) then
            GameTooltip:AddLine(time_on_text .. ", answering", 0.25, 0.8, 0.4)
        else
            GameTooltip:AddLine(time_on_text .. ", standing by", 1, 0.82, 0)
        end
    end

    if #shared.other_ledgers < 2 then
        GameTooltip:AddLine("Gray: no other ledger heard yet this session", 0.6, 0.6, 0.6)
    end

    if shared.last_roll_call == nil then
        GameTooltip:AddLine("No roll call yet", 0.6, 0.6, 0.6)
    else
        GameTooltip:AddLine("Last roll call: " .. date("%I:%M%p", shared.last_roll_call), 0.6, 0.6, 0.6)
    end

    GameTooltip:Show()
end


local function refreshView()
    shared.rebuildIgnoreRows()
    updateRangeButtons()
    updateSyncStatus()
    shared.showLedgerStatus()

    local start_date, end_date = getRangeDates(start_date_field, end_date_field)

    if start_date == nil then
        message_label:SetText("Dates need to look like 2026-11-04, with the start on or before the end")
        return
    end

    message_label:SetText("")

    local payments = getPaymentsInRange(start_date, end_date)

    updateTotals(getPlayerTotals(payments))
    updatePayments(payments)
end


-- On the delete list it's hidden everywhere. The sync app shares the list with every
-- other ledger, and nothing ever comes off it, so this can't be undone from here.
local function deletePayment(ledger_row)
    table.insert(tithe_ledger.delete, ledger_row.transactionID)
    refreshView()
end


-- The payment's row is passed in as the popup's data
StaticPopupDialogs["DEEPRUN_DELETE_PAYMENT"] = {
    text = "Delete %s's payment of %s?\n\nIt's hidden on every ledger once it syncs, and can't be undone.",
    button1 = "Delete",
    button2 = "Cancel",
    OnAccept = function(self, ledger_row)
        deletePayment(ledger_row)
    end,
    timeout = 0,
    hideOnEscape = true,
    showAlert = true,
}


------------------------------------------------------------
-- Range buttons: fill in the two date fields
------------------------------------------------------------

-- A week, Monday to Sunday, the same weeks as the leaderboard. 0 is this week, 1 is last week.
-- This week's Sunday can be in the future.
-- Tradeoff: it goes by your computer's calendar, not the realm's, so if they're on different
-- days, the edges are a few hours off from the leaderboard's.
local function fillWeeksAgo(weeks_ago)
    local today = date("*t")
    local days_since_monday = (today.wday + 5) % 7   -- wday is 1 for Sunday, so Monday is 2
    local monday_day = today.day - days_since_monday - 7 * weeks_ago
    local monday = time({ year = today.year, month = today.month, day = monday_day, hour = 12 })
    local sunday = time({ year = today.year, month = today.month, day = monday_day + 6, hour = 12 })

    start_date_field:SetText(date("%Y-%m-%d", monday))
    end_date_field:SetText(date("%Y-%m-%d", sunday))
end

local function fillWeek()
    active_range = "week"
    fillWeeksAgo(0)
end

local function fillPrevWeek()
    active_range = "prev_week"
    fillWeeksAgo(1)
end

-- This month, the 1st to the last day. Day 0 of next month is the last day of this one.
local function fillMonth()
    active_range = "month"

    local today = date("*t")
    local first_day = time({ year = today.year, month = today.month, day = 1, hour = 12 })
    local last_day = time({ year = today.year, month = today.month + 1, day = 0, hour = 12 })

    start_date_field:SetText(date("%Y-%m-%d", first_day))
    end_date_field:SetText(date("%Y-%m-%d", last_day))
end

-- From the oldest tithe in the ledger to today
local function fillAll()
    active_range = "all"

    local first_date = time()
    for row_number, row in ipairs(tithe_ledger.data) do
        if row.time < first_date then
            first_date = row.time
        end
    end

    start_date_field:SetText(date("%Y-%m-%d", first_date))
    end_date_field:SetText(date("%Y-%m-%d"))
end

-- Typed dates: none of the range buttons stay lit
local function useTypedDates()
    active_range = "custom"
end


------------------------------------------------------------
-- window
------------------------------------------------------------

-- A scrolling list inside a list box, rows 532 wide. Returns the scroll child the rows go on.
local function makeScrollList(list_box)
    local scroll = CreateFrame("ScrollFrame", nil, list_box, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", list_box, "TOPLEFT", 8, -6)
    scroll:SetPoint("BOTTOMRIGHT", list_box, "BOTTOMRIGHT", -28, 6)

    local scroll_child = CreateFrame("Frame", nil, scroll)
    scroll_child:SetSize(532, 100)
    scroll:SetScrollChild(scroll_child)

    return scroll_child
end


-- The Personnel page (Personnel.lua) builds its list out of the same pieces
shared.makeListBox = makeListBox
shared.makeListRow = makeListRow
shared.makeHeading = makeHeading
shared.makeScrollList = makeScrollList


-- The eye is open on Tithes and crossed out on Personnel. Hovering names the page it switches to.
local function showTithes()
    personnel_frame:Hide()
    main_frame:Show()
    switch_button:SetButtonArtKit("128-redbutton-visibilityon")
    switch_button.tooltip = "Personnel"
end


local function showPersonnelPage()
    main_frame:Hide()
    personnel_frame:Show()
    switch_button:SetButtonArtKit("128-redbutton-visibilityoff")
    switch_button.tooltip = "Tithes"
end


local function showSwitchTooltip()
    GameTooltip:SetOwner(switch_button, "ANCHOR_TOP")
    GameTooltip:SetText(switch_button.tooltip)
    GameTooltip:Show()
end


-- Blizzard's red eye button in the guild window's top bar, left of their arrow and X.
-- Above the bar's own art, which sits at level 510. It only shows while our page is up.
local function buildSwitchButton()
    switch_button = CreateFrame("Button", nil, ledger_page, "UIButtonTemplate")
    switch_button:SetSize(eye_button_width, eye_button_height)
    switch_button:SetPoint("RIGHT", CommunitiesFrame.MaximizeMinimizeFrame, "LEFT", 1, eye_button_up)
    switch_button:SetFrameLevel(511)

    switch_button:SetOnClickHandler(function()
        if personnel_frame:IsShown() then
            showTithes()
        else
            showPersonnelPage()
        end

        -- The mouse is still on it, so the tooltip changes with the page
        showSwitchTooltip()
    end)
    switch_button:SetScript("OnEnter", showSwitchTooltip)
    switch_button:SetScript("OnLeave", GameTooltip_Hide)
end


local function buildPersonnelPage()
    personnel_frame = CreateFrame("Frame", nil, ledger_page)
    personnel_frame:SetAllPoints()
    personnel_frame:Hide()

    shared.buildPersonnelPage(personnel_frame)
end


-- The Tithes page, about 635 by 377.
-- Opening it fills in this week the first time, then keeps whatever range was picked.
local function buildTithesPage()
    main_frame = CreateFrame("Frame", nil, ledger_page)
    main_frame:SetAllPoints()

    main_frame:SetScript("OnShow", function()
        if start_date_field:GetText() == "" then
            fillWeek()
        end

        refreshView()
    end)

    -- Range row: [Week] [Prev week] [Month] [All]   [start date] to [end date] [Go]
    week_button = makeButton(main_frame, "Week", 60)
    week_button:SetPoint("TOPLEFT", main_frame, "TOPLEFT", 12, -10)
    week_button:SetScript("OnClick", function()
        fillWeek()
        refreshView()
    end)

    prev_week_button = makeButton(main_frame, "Prev week", 76)
    prev_week_button:SetPoint("LEFT", week_button, "RIGHT", 4, 0)
    prev_week_button:SetScript("OnClick", function()
        fillPrevWeek()
        refreshView()
    end)

    month_button = makeButton(main_frame, "Month", 60)
    month_button:SetPoint("LEFT", prev_week_button, "RIGHT", 4, 0)
    month_button:SetScript("OnClick", function()
        fillMonth()
        refreshView()
    end)

    all_button = makeButton(main_frame, "All", 60)
    all_button:SetPoint("LEFT", month_button, "RIGHT", 4, 0)
    all_button:SetScript("OnClick", function()
        fillAll()
        refreshView()
    end)

    start_date_field = CreateFrame("EditBox", nil, main_frame, "InputBoxTemplate")
    start_date_field:SetSize(86, 20)
    start_date_field:SetPoint("LEFT", all_button, "RIGHT", 24, 0)
    start_date_field:SetAutoFocus(false)
    start_date_field:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        useTypedDates()
        refreshView()
    end)

    local to_label = main_frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    to_label:SetPoint("LEFT", start_date_field, "RIGHT", 6, 0)
    to_label:SetText("to")

    end_date_field = CreateFrame("EditBox", nil, main_frame, "InputBoxTemplate")
    end_date_field:SetSize(86, 20)
    end_date_field:SetPoint("LEFT", to_label, "RIGHT", 12, 0)
    end_date_field:SetAutoFocus(false)
    end_date_field:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
        useTypedDates()
        refreshView()
    end)

    local go_button = makeButton(main_frame, "Go", 40)
    go_button:SetPoint("LEFT", end_date_field, "RIGHT", 8, 0)
    go_button:SetScript("OnClick", function()
        useTypedDates()
        refreshView()
    end)

    message_label = main_frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    message_label:SetPoint("TOPLEFT", main_frame, "TOPLEFT", 14, -38)

    -- Three dots at the end of the sync row: us, then the other two ledgers. Hover for who's who.
    status_frame = CreateFrame("Frame", nil, main_frame)
    status_frame:SetSize(44, 12)
    status_frame:SetPoint("TOPRIGHT", main_frame, "TOPRIGHT", -14, -41)
    status_frame:SetScript("OnEnter", showStatusTooltip)
    status_frame:SetScript("OnLeave", GameTooltip_Hide)

    for dot_number = 1, 3 do
        local dot = status_frame:CreateTexture(nil, "OVERLAY")
        dot:SetSize(12, 12)
        dot:SetPoint("LEFT", status_frame, "LEFT", 16 * (dot_number - 1), 0)
        status_dots[dot_number] = dot
    end

    sync_label = main_frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sync_label:SetPoint("RIGHT", status_frame, "LEFT", -8, 0)

    -- Totals: title and headings on the window, the list in its box under them
    local totals_box = makeListBox(main_frame)
    totals_box:SetPoint("TOPLEFT", main_frame, "TOPLEFT", 8, -92)
    totals_box:SetPoint("TOPRIGHT", main_frame, "TOPRIGHT", -8, -92)
    totals_box:SetHeight(104)

    local totals_title = main_frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    totals_title:SetPoint("BOTTOMLEFT", totals_box, "TOPLEFT", 4, 22)
    totals_title:SetText("Totals")

    grand_total_label = main_frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    grand_total_label:SetPoint("BOTTOMRIGHT", totals_box, "TOPRIGHT", -4, 22)

    -- Each heading sits over its column. The right ones are 44 in, for the scroll bar.
    makeHeading(totals_box, "Player", "LEFT", 16)
    makeHeading(totals_box, "Payments", "LEFT", 208)
    makeHeading(totals_box, "Share", "LEFT", 308)
    makeHeading(totals_box, "Total", "RIGHT", -44)

    totals_scroll_child = makeScrollList(totals_box)

    totals_message = totals_scroll_child:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    totals_message:SetPoint("TOPLEFT", totals_scroll_child, "TOPLEFT", 8, -2)

    -- Payments: the same, filling the rest of the page
    local payments_box = makeListBox(main_frame)
    payments_box:SetPoint("TOPLEFT", totals_box, "BOTTOMLEFT", 0, -46)
    payments_box:SetPoint("BOTTOMRIGHT", main_frame, "BOTTOMRIGHT", -8, 8)

    local payments_title = main_frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    payments_title:SetPoint("BOTTOMLEFT", payments_box, "TOPLEFT", 4, 22)
    payments_title:SetText("Payments")

    makeHeading(payments_box, "Sent", "LEFT", 16)
    makeHeading(payments_box, "Player", "LEFT", 138)
    makeHeading(payments_box, "Gold", "RIGHT", -146)
    makeHeading(payments_box, "Verified", "RIGHT", -96)

    payments_scroll_child = makeScrollList(payments_box)

    payments_message = payments_scroll_child:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    payments_message:SetPoint("TOPLEFT", payments_scroll_child, "TOPLEFT", 8, -2)
end


function shared.refreshIfOpen()
    -- Item info can arrive during the loading screen, before the window's built
    if main_frame == nil then
        return
    end

    if main_frame:IsVisible() then
        refreshView()
    end
end


------------------------------------------------------------
-- Startup and slash command
------------------------------------------------------------

-- The sync app writes the gist into incoming_rows.lua, which loads on /reload:
--   shared.incoming_rows = { data = { ... }, delete = { ... } }, the same shape as tithe_ledger.
-- It holds the whole ledger, so most rows here are ones we already have.
local function mergeIncomingRows()
    if shared.incoming_rows == nil then
        return
    end

    -- Still the old mail-era list, from before the sync app wrote data and delete
    if shared.incoming_rows.data == nil then
        return
    end

    local saved_rows = {}
    for row_number, row in ipairs(tithe_ledger.data) do
        saved_rows[row.transactionID] = row
    end

    for row_number, row in ipairs(shared.incoming_rows.data) do
        local saved_row = saved_rows[row.transactionID]

        if saved_row == nil then
            table.insert(tithe_ledger.data, row)
            saved_rows[row.transactionID] = row
        elseif row.verified == 1 then
            saved_row.verified = 1
        end
    end
end


-- Adds every deleted ID we don't have yet
local function mergeIncomingDeletes()
    if shared.incoming_rows == nil then
        return
    end

    if shared.incoming_rows.delete == nil then
        return
    end

    local saved_deletes = {}
    for delete_number, transaction_id in ipairs(tithe_ledger.delete) do
        saved_deletes[transaction_id] = true
    end

    for delete_number, transaction_id in ipairs(shared.incoming_rows.delete) do
        if not saved_deletes[transaction_id] then
            table.insert(tithe_ledger.delete, transaction_id)
            saved_deletes[transaction_id] = true
        end
    end
end


local function buildSeenTransactionIDs()
    shared.seen_transaction_ids = {}

    for row_number, row in ipairs(tithe_ledger.data) do
        shared.seen_transaction_ids[row.transactionID] = true
    end
end


-- One side tab, under Tithe's if Tithe's installed, otherwise in its place.
-- Its page holds Tithes and Personnel, and opens on Tithes.
local function createLedgerTabAndPage()
    local slot = 1
    if C_AddOns.IsAddOnLoaded("DeeprunTithe") then
        slot = 2
    end

    ledger_page = shared.makeGuildPage()
    buildTithesPage()
    buildPersonnelPage()
    buildSwitchButton()
    showTithes()

    -- The version is ## Version: in DeeprunLedger.toc. The sync app checks the same number.
    local version = C_AddOns.GetAddOnMetadata(addon_name, "Version")
    ledger_tab = shared.makeGuildTab(slot, "Interface\\Icons\\INV_Misc_Book_09",
        "Deeprun Ledger " .. version, ledger_page)
end


-- Every deeprun message comes here, and goes to the one thing that handles its type
local function listen(message, sender)
    local message_type = strsplit("|", message)

    if message_type == "RDY" and shared.sentByLedgerRank(sender) then
        shared.heardReady(message, sender)
        shared.showLedgerStatus()
    end

    if message_type == "SBY" and shared.sentByLedgerRank(sender) then
        shared.heardStandby(message, sender)
        shared.showLedgerStatus()
    end

    if message_type == "ROW" then
        shared.saveRow(message, sender)
    end

    if message_type == "DNE" then
        shared.commandDone(message, sender)
    end

    if message_type == "LDR" then
        shared.answerLeaderboard()
    end

    if message_type == "RDY?" then
        shared.answerReadyQuestion()
    end

    if message_type == "ACC" then
        shared.heardAccount(message, sender)
        shared.showPersonnel()
    end
end


local ledger_events = CreateFrame("Frame")
ledger_events:RegisterEvent("PLAYER_LOGIN")
ledger_events:RegisterEvent("CHAT_MSG_ADDON")
ledger_events:RegisterEvent("ADDON_LOADED")

ledger_events:SetScript("OnEvent", function(self, event, ...)
    if event == "PLAYER_LOGIN" then
        -- First time on this account, or a mail-era ledger. Those rows are already in the gist and sync brings them back.
        if tithe_ledger == nil or tithe_ledger.data == nil then
            tithe_ledger = { data = {}, delete = {} }
        end

        -- Added after data and delete, so older saved files don't have them yet
        if tithe_ledger.accounts == nil then
            tithe_ledger.accounts = {}
        end

        if tithe_ledger.mains == nil then
            tithe_ledger.mains = {}
        end

        mergeIncomingRows()
        mergeIncomingDeletes()
        shared.mergeIncomingAccounts()
        shared.rebuildIgnoreRows()
        buildSeenTransactionIDs()
        checkSyncAtLogin()
        C_ChatInfo.RegisterAddonMessagePrefix(shared.prefix)

        -- The guild window may have loaded already, before we were listening
        if C_AddOns.IsAddOnLoaded("Blizzard_Communities") then
            createLedgerTabAndPage()
        end

    -- Only after login, so Tithe has loaded by then if it's installed.
    -- Before login, the PLAYER_LOGIN above does it.
    elseif event == "ADDON_LOADED" and ... == "Blizzard_Communities" and IsLoggedIn() then
        createLedgerTabAndPage()

    elseif event == "CHAT_MSG_ADDON" then
        local message_prefix, message, channel, sender = ...
        if message_prefix == shared.prefix then
            listen(message, sender)
        end
    end
end)


-- Opens the guild window on the Ledger's tab
function shared.openLedger()
    if not (CommunitiesFrame ~= nil and CommunitiesFrame:IsShown()) then
        ToggleGuildFrame()
    end

    shared.pickGuildTab(ledger_tab)
end


-- /drl opens the Ledger. /drl settings opens Personnel, where the settings are now.
SLASH_DEEPRUNLEDGER1 = "/drl"
SlashCmdList["DEEPRUNLEDGER"] = function(typed_text)
    shared.openLedger()

    if typed_text == "settings" then
        showPersonnelPage()
    end
end
