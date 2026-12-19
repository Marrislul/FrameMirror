-- Frame Mirror for WoW Forever: while Edit Mode is open, the player and the target frame
-- follow each other. Move one, and the other goes to the same spot on the opposite side.
--
-- Edit Mode must not be tainted by us, so this never writes into its tables. The other
-- frame is moved with the plain frame functions, and its position is added to the saved
-- layout through C_EditMode right after the game has saved it.

local UNIT_FRAMES = Enum.EditModeSystem.UnitFrame
local PARTNER = { [PlayerFrame] = TargetFrame, [TargetFrame] = PlayerFrame }
local OPPOSITE = {
    LEFT = "RIGHT", TOPLEFT = "TOPRIGHT", BOTTOMLEFT = "BOTTOMRIGHT",
    RIGHT = "LEFT", TOPRIGHT = "TOPLEFT", BOTTOMRIGHT = "BOTTOMLEFT",
}

-- Both frames have the same size, but compared to the player's bars, the target's are drawn
-- 2 pixels higher and about 1 further out in theirs. With FrameMirrorDB.fixOffset, the
-- target frame is moved by that much, so the bars mirror each other.
local TARGET_LEFT, TARGET_DOWN = 1, 2

-- The last mirrored move, until Edit Mode closes: frame = the one the player moved,
-- anchor = where it is now, mirrored = the anchor its partner got.
local lastMove
local liveAnchor -- the partner's anchor during a drag

--------------------------------------------------------------------------------
-- Positions
--
-- Anchors look like the ones in Edit Mode's layouts: { point, relativeTo,
-- relativePoint, offsetX, offsetY }, with offsets for a frame at scale 1.
--------------------------------------------------------------------------------

local function Place(frame, anchor)
    local scale = frame:GetScale()
    frame:ClearAllPointsBase()
    frame:SetPointBase(anchor.point, anchor.relativeTo, anchor.relativePoint, anchor.offsetX / scale, anchor.offsetY / scale)
end

-- What to add to the mirrored position of this frame's partner, right and up
local function PartnerOffset(frame)
    if not FrameMirrorDB.fixOffset then return 0, 0 end
    local scale = TargetFrame:GetScale()
    return -TARGET_LEFT * scale, (frame == PlayerFrame and -TARGET_DOWN or TARGET_DOWN) * scale
end

-- The frame's center, mirrored at the middle of the screen
local function MirroredCenter(frame)
    local scale = frame:GetScale()
    local x, y = frame:GetCenter()
    local middleX, middleY = UIParent:GetCenter()
    local right, up = PartnerOffset(frame)
    return {
        point = "CENTER", relativeTo = "UIParent", relativePoint = "CENTER",
        offsetX = middleX - x * scale + right, offsetY = y * scale - middleY + up,
    }
end

local function MirroredAnchor(frame)
    local point, relativeTo, relativePoint, x, y = frame:GetPoint(1)
    if relativeTo ~= UIParent or frame:GetNumPoints() > 1 then
        return MirroredCenter(frame) -- it snapped to another frame
    end
    local scale = frame:GetScale()
    local right, up = PartnerOffset(frame)
    return {
        point = OPPOSITE[point] or point, relativeTo = "UIParent", relativePoint = OPPOSITE[relativePoint] or relativePoint,
        offsetX = -x * scale + right, offsetY = y * scale + up,
    }
end

local function HangsOn(frame, other)
    while frame and frame ~= other do
        frame = select(2, frame:GetPoint(1))
    end
    return frame == other
end

--------------------------------------------------------------------------------
-- Moving
--------------------------------------------------------------------------------

local function CanMirror()
    return FrameMirrorDB.enabled and not InCombatLockdown()
end

local dragWatcher = CreateFrame("Frame")
dragWatcher:Hide()
dragWatcher:SetScript("OnUpdate", function(self)
    if self.frame.isDragging and CanMirror() then
        liveAnchor = MirroredCenter(self.frame)
        Place(PARTNER[self.frame], liveAnchor)
    else
        self:Hide()
    end
end)

local function OnDragStart(frame)
    liveAnchor = nil
    dragWatcher.frame = frame
    dragWatcher:SetShown(frame.isDragging)
end

local function OnMoved(frame)
    local partner = PARTNER[frame]
    if not partner then return end
    lastMove = nil
    if not CanMirror() then return end

    local mirrored
    if HangsOn(frame, partner) then
        -- Both met in the middle and snapped together, so the partner stays where it is.
        mirrored = liveAnchor
        if not mirrored then return end
    else
        mirrored = MirroredAnchor(frame)
        Place(partner, mirrored)
    end
    lastMove = { frame = frame, anchor = CopyTable(frame.systemInfo.anchorInfo), mirrored = mirrored }
end

local function OnReverted(_, frame)
    if lastMove and lastMove.frame == frame and not InCombatLockdown() then
        Place(PARTNER[frame], PARTNER[frame].systemInfo.anchorInfo)
    end
    if PARTNER[frame] then
        lastMove = nil
    end
end

--------------------------------------------------------------------------------
-- Saving
--------------------------------------------------------------------------------

local function SystemInfo(layout, frame)
    for _, info in ipairs(layout.systems) do
        if info.system == UNIT_FRAMES and info.systemIndex == frame.systemIndex then
            return info
        end
    end
end

local function IsSameAnchor(a, b)
    return a.point == b.point and a.relativeTo == b.relativeTo and a.relativePoint == b.relativePoint
        and math.abs(a.offsetX - b.offsetX) < 0.5 and math.abs(a.offsetY - b.offsetY) < 0.5
end

-- Edit Mode only knows about the frame the player moved. This adds the partner's position
-- to the saved layout, and has to do so again after every save until Edit Mode closes.
local function SaveMirrored(layoutIndex)
    local move = lastMove
    if not move then return end

    -- the game's own layouts come first in the list, but GetLayouts leaves them out
    local info = C_EditMode.GetLayouts()
    local layouts = EditModePresetLayoutManager:GetCopyOfPresetLayouts()
    tAppendAll(layouts, info.layouts)
    info.layouts = layouts

    local layout = layouts[layoutIndex or info.activeLayout]
    if not layout or layout.layoutType == Enum.EditModeLayoutType.Preset then return end
    local moved, partner = SystemInfo(layout, move.frame), SystemInfo(layout, PARTNER[move.frame])
    -- only a layout that has the move in it (not the old one when saving as a new layout)
    if not moved or not partner or not IsSameAnchor(moved.anchorInfo, move.anchor) then return end

    partner.anchorInfo = CopyTable(move.mirrored)
    partner.anchorInfo2 = nil
    partner.isInDefaultPosition = false
    C_EditMode.SaveLayouts(info)

    -- A new layout gets applied before our change is in it, so put the partner back.
    C_Timer.After(0, function()
        if lastMove == move and not InCombatLockdown() then
            Place(PARTNER[move.frame], move.mirrored)
        end
    end)
end

--------------------------------------------------------------------------------
-- Checkboxes below the Edit Mode window
--------------------------------------------------------------------------------

-- Roughly, so it doesn't matter if they were mirrored with the offset or without
local function IsMirrored()
    local anchor = MirroredCenter(PlayerFrame)
    local scale = TargetFrame:GetScale()
    local x, y = TargetFrame:GetCenter()
    local middleX, middleY = UIParent:GetCenter()
    return math.abs(x * scale - middleX - anchor.offsetX) < 3 and math.abs(y * scale - middleY - anchor.offsetY) < 3
end

-- Frames that are already mirrored change right away, others with their next move.
local function SetFixOffset(value)
    local frame = lastMove and lastMove.frame or (IsMirrored() and PlayerFrame)
    FrameMirrorDB.fixOffset = value
    if frame and CanMirror() then
        OnMoved(frame)
        SaveMirrored() -- does nothing while the move itself isn't saved yet
    end
end

local panel

local function CreateCheckbox(row, text, tooltip, checked, onClick)
    local check = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
    check:SetSize(28, 28)
    check:SetPoint("TOPLEFT", 14, 16 - row * 28)
    check:SetChecked(checked)

    check.label = check:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    check.label:SetPoint("LEFT", check, "RIGHT", 4, 0)
    check.label:SetText(text)
    check:SetHitRectInsets(0, -check.label:GetStringWidth() - 4, 0, 0)

    check:SetScript("OnClick", function(self)
        onClick(self:GetChecked())
        PlaySound(self:GetChecked() and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF)
    end)
    check:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(text)
        GameTooltip:AddLine(tooltip, 1, 1, 1, true)
        GameTooltip:Show()
    end)
    check:SetScript("OnLeave", GameTooltip_Hide)
    return check
end

local function CreatePanel()
    panel = CreateFrame("Frame", nil, UIParent)
    panel:SetFrameStrata("DIALOG")
    panel:SetClampedToScreen(true)
    panel:EnableMouse(true)
    panel:SetPoint("TOP", EditModeManagerFrame, "BOTTOM", 0, -2)
    CreateFrame("Frame", nil, panel, "DialogBorderTranslucentTemplate")

    local fixOffset
    local function UpdateFixOffset()
        fixOffset:SetEnabled(FrameMirrorDB.enabled)
        fixOffset.label:SetFontObject(FrameMirrorDB.enabled and "GameFontHighlight" or "GameFontDisable")
    end
    local enabled = CreateCheckbox(1, "Mirror player and target frame",
        "Move one of the two frames and the other one follows on the opposite side of the screen.",
        FrameMirrorDB.enabled, function(value)
            FrameMirrorDB.enabled = value
            UpdateFixOffset()
        end)
    fixOffset = CreateCheckbox(2, "Fix target portrait graphic offset",
        "The game draws the target frame's graphics slightly higher and further right than the player frame's. "
            .. "This makes up for it, so the bars mirror each other. Turn it off to mirror the Edit Mode boxes exactly.",
        FrameMirrorDB.fixOffset, SetFixOffset)
    UpdateFixOffset()

    panel:SetSize(math.max(enabled.label:GetStringWidth(), fixOffset.label:GetStringWidth()) + 62, 80)
end

--------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------

EventUtil.ContinueOnAddOnLoaded("FrameMirror", function()
    FrameMirrorDB = FrameMirrorDB or { enabled = true }
    if FrameMirrorDB.fixOffset == nil then FrameMirrorDB.fixOffset = true end

    for frame in pairs(PARTNER) do
        hooksecurefunc(frame, "OnDragStart", OnDragStart)
        hooksecurefunc(frame, "ResetToDefaultPosition", OnMoved)
    end
    hooksecurefunc(EditModeManagerFrame, "OnSystemPositionChange", function(_, frame) OnMoved(frame) end)
    hooksecurefunc(EditModeManagerFrame, "RevertSystemChanges", OnReverted)
    hooksecurefunc(C_EditMode, "OnLayoutAdded", SaveMirrored)
    hooksecurefunc(C_EditMode, "SetActiveLayout", function() lastMove = nil end)

    local owner = {}
    EventRegistry:RegisterCallback("EditMode.SavedLayouts", function() SaveMirrored() end, owner)
    EventRegistry:RegisterCallback("EditMode.Enter", function()
        lastMove = nil
        if not panel then CreatePanel() end
        panel:Show()
    end, owner)
    EventRegistry:RegisterCallback("EditMode.Exit", function()
        lastMove = nil
        dragWatcher:Hide()
        if panel then panel:Hide() end
    end, owner)
end)
