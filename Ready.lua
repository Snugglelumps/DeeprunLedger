-- Deeprun Ledger: which ledger answers, and the guild's settings
-- One ledger answers at a time: the one that's been on longest. It ACKs rows and answers LDR.
-- Every ledger saves every row it hears, answering or not.
--
-- RDY? is a roll call. Tithes send it at login, and ledgers send it too (askIfItsTime).
--   1. Every ledger replies SBY with the time it logged on.
--   2. Two seconds later, each one works out who's oldest from the replies.
--   3. The oldest sends RDY, and answers until the next roll call.
-- Only a roll call changes who answers. Hearing another ledger's RDY doesn't.
-- A /reload counts as logging on, so it goes to the back of the line.
--
-- Ledgers from before the roll call send SBY with no logon time, so they're never picked as oldest.
-- They still stand down when they hear our RDY.
--
-- The settings ride in RDY. The newest settings time wins, for every ledger and every tithe.
--
-- Saved (see DeeprunLedger.toc):
--   ledger_settings  { time = <server time they were made, 0 for the defaults>, text = "r=0.05;t=0;l=20;c=1;" }

local addon_name, shared = ...

-- Settings
local ready_every_seconds = 240            -- the answering ledger holds a roll call this often
local silence_before_asking_seconds = 300  -- the others hold one after this long without a RDY
local wait_for_replies_seconds = 2
local skip_question_seconds = 5            -- we replied this recently, so another RDY? is skipped
local reply_counts_for_seconds = 10        -- longer than the two above together, so a skipped reply still counts

-- Made at login and kept for the session. Tells our own messages apart from another ledger's.
local ledger_id = nil
local player_name = nil       -- full "First Last" name, the same as the sender other ledgers see
local last_ready_sent = 0     -- GetServerTime() of our last RDY
local last_ready_heard = 0    -- GetServerTime() of the last RDY from any ledger, our own included
local last_standby_sent = 0   -- GetServerTime() of our last SBY

-- Every other ledger we've heard a RDY or SBY from this session, first heard first:
--   { name = ..., last_heard = ..., logged_on = <nil for a ledger from before the roll call> }
-- By name, since a ledger's ID changes every login.
shared.other_ledgers = {}

-- The name of the oldest ledger at the last roll call, which can be us. Nil until our first one.
shared.answering_ledger = nil

-- For the status dots' tooltip too (DeeprunLedger.lua). Both are GetServerTime().
shared.logged_on = nil        -- when we logged on or reloaded
shared.last_roll_call = nil   -- when we last worked out who's oldest


local function send(message)
    C_ChatInfo.SendAddonMessage(shared.prefix, message, "GUILD")
end


function shared.isAnswering()
    return shared.answering_ledger == player_name
end


local function sendReady()
    send(shared.rdyMessage(ledger_id, ledger_settings.time))
    last_ready_sent = GetServerTime()
end


-- Are we in the top three ranks? Not until the guild roster has loaded, just after login.
-- Before that we can't hear the other ledgers either, so we stay out of roll calls.
local function isLedgerRank()
    return shared.sentByLedgerRank(player_name)
end


-- Checked every 10 seconds. Holds a roll call if one's due:
--   just after login, if no RDY has come yet
--   every 4 minutes, if we're the one answering
--   after 5 minutes without a RDY, if we're not. The answering ledger must have left.
local function askIfItsTime()
    if not isLedgerRank() then
        return
    end

    if shared.isAnswering() and GetServerTime() - last_ready_sent < ready_every_seconds then
        return
    end

    if not shared.isAnswering() and GetServerTime() - last_ready_heard < silence_before_asking_seconds then
        return
    end

    send(shared.readyQuestionMessage())
end


-- The replies are in. The earliest logon answers. Logged on the same second, it goes by name.
local function pickOldest()
    local oldest_name = player_name
    local oldest_logged_on = shared.logged_on

    for _, ledger in ipairs(shared.other_ledgers) do
        if ledger.logged_on ~= nil and GetServerTime() - ledger.last_heard <= reply_counts_for_seconds then
            if ledger.logged_on < oldest_logged_on
                or (ledger.logged_on == oldest_logged_on and ledger.name < oldest_name) then
                oldest_name = ledger.name
                oldest_logged_on = ledger.logged_on
            end
        end
    end

    shared.answering_ledger = oldest_name
    shared.last_roll_call = GetServerTime()

    if shared.isAnswering() then
        sendReady()
    end

    shared.showLedgerStatus()
end


-- RDY? from a tithe or a ledger, our own included
function shared.answerReadyQuestion()
    if not isLedgerRank() then
        return
    end

    if GetServerTime() - last_standby_sent < skip_question_seconds then
        return
    end

    last_standby_sent = GetServerTime()
    send("SBY|" .. ledger_id .. "|" .. shared.logged_on)
    C_Timer.After(wait_for_replies_seconds, pickOldest)
end


local function useNewSettings(settings_time, settings_text)
    ledger_settings = { time = settings_time, text = settings_text }
    shared.useSettings(settings_text)
    shared.refreshIfOpen()
end


-- Finds the ledger in the list, or adds it, and marks it as just heard
local function rememberLedger(sender)
    for _, ledger in ipairs(shared.other_ledgers) do
        if ledger.name == sender then
            ledger.last_heard = GetServerTime()
            return ledger
        end
    end

    local new_ledger = { name = sender, last_heard = GetServerTime() }
    table.insert(shared.other_ledgers, new_ledger)
    return new_ledger
end


-- RDY from any ledger, our own included
function shared.heardReady(message, sender)
    local message_type, sender_id, settings_time, settings_text = strsplit("|", message)
    settings_time = tonumber(settings_time)

    last_ready_heard = GetServerTime()

    if sender_id == ledger_id then
        return
    end

    rememberLedger(sender)

    -- An old ledger, or a RDY typed by hand, has no settings
    if settings_time == nil then
        return
    end

    if settings_time > ledger_settings.time then
        useNewSettings(settings_time, settings_text)
    end

    -- Theirs are older, like an officer back after a week away. We send ours so everyone,
    -- that ledger too, gets the newer ones. It doesn't change who answers.
    if settings_time < ledger_settings.time then
        sendReady()
    end
end


-- SBY from a ledger replying to a roll call, our own included
function shared.heardStandby(message, sender)
    local message_type, sender_id, sender_logged_on = strsplit("|", message)

    if sender_id == ledger_id then
        return
    end

    local ledger = rememberLedger(sender)
    ledger.logged_on = tonumber(sender_logged_on)
end


-- An officer saved new settings: they're the newest now, and everyone hears them straight away
function shared.saveSettings(settings_text)
    useNewSettings(GetServerTime(), settings_text)
    sendReady()
end


local ready_frame = CreateFrame("Frame")
ready_frame:RegisterEvent("PLAYER_LOGIN")

ready_frame:SetScript("OnEvent", function(self, event)
    if ledger_settings == nil then
        ledger_settings = { time = 0, text = shared.settingsText() }
    end

    shared.useSettings(ledger_settings.text)
    ledger_id = tostring(math.random(1, 999999999))

    player_name = GetUnitName("player", true)
    shared.logged_on = GetServerTime()

    -- The status dots too, since a ledger going quiet is on a clock, not a message
    C_Timer.NewTicker(10, function()
        askIfItsTime()
        shared.showLedgerStatus()
    end)
end)
