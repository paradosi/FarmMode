--[[ FarmMode
     Author: paradosi-Dreamscythe
     MIT License

     Centres and enlarges the minimap on demand for gathering routes.
     Single file, no libraries -- deliberately, since this toggles constantly
     and the point is to cost nothing when idle.

     The hard part is RESTORING the minimap, not moving it. SaveMinimapPosition
     snapshots the original point and zoom before farm mode touches anything,
     and the toggle puts them back exactly; that is what lets this coexist with
     ElvUI, SexyMap and friends. Anything you change about how the minimap is
     anchored must be tested against those.

     Ships three TOCs. The bare FarmMode.toc is the TBC Anniversary build
     (20506) -- the client falls back to it when no flavour-specific file
     exists -- alongside FarmMode-Mainline.toc and FarmMode_Vanilla.toc.

     Cross-version note: guard newer frame METHODS, not just C_* namespaces.
     v1.4.2 exists only because SetObeyStepOnDrag is absent on Classic Era.
]]

local addonName = ...
local farming = false
local db
local settingsCategory
local optionsPanel
local originalZoom
local originalScale
local originalAlpha
local originalPoint = {}
local savedScripts      -- another addon's Minimap drag scripts, put back by DisableDrag
local hiddenClutter = {} -- frames farm mode hid; only these are shown again
local addonVersion = "?"

-- Keybinding globals
BINDING_HEADER_FARMMODE = "FarmMode"
BINDING_NAME_FARMMODE_TOGGLE = "Toggle Farm Mode"

local defaults = {
    scale = 1.5,
    xOffset = 0,
    yOffset = 300,
    draggable = true,
    zoom = 0,
    opacity = 100,
    hideClutter = false,
}

-- Paths, not just global names: Retail keeps most minimap buttons as child keys
-- (Minimap.ZoomIn, MinimapCluster.Tracking) and Classic has MinimapCluster.BorderTop.
-- Whatever a client lacks resolves to nil and is skipped.
local clutterFrames = {
    "MinimapZoomIn", "MinimapZoomOut", "Minimap.ZoomIn", "Minimap.ZoomOut",
    "MiniMapWorldMapButton",
    "MiniMapTracking", "MinimapCluster.Tracking",
    "MinimapZoneTextButton", "MinimapCluster.ZoneTextButton",
    "MinimapToggleButton",
    "MinimapCluster.BorderTop",
    "GameTimeFrame",
    "AddonCompartmentFrame",
    "ExpansionLandingPageMinimapButton",
}

local function ResolveFrame(path)
    local f = _G
    for key in path:gmatch("[^.]+") do
        if type(f) ~= "table" then return nil end
        f = f[key]
    end
    return f
end

-- Event frame
local frame = CreateFrame("Frame", "FarmModeFrame", UIParent)
frame:RegisterEvent("ADDON_LOADED")

local function InitDB()
    if not FarmModeDB then FarmModeDB = {} end
    for k, v in pairs(defaults) do
        if FarmModeDB[k] == nil then
            FarmModeDB[k] = v
        end
    end
    -- Migrate old 0.0-1.0 opacity values to 0-100 range
    if FarmModeDB.opacity and FarmModeDB.opacity <= 1 then
        FarmModeDB.opacity = math.floor(FarmModeDB.opacity * 100 + 0.5)
    end
    db = FarmModeDB
end

local function HideMinimapClutter()
    for _, path in ipairs(clutterFrames) do
        local f = ResolveFrame(path)
        if type(f) == "table" and f.IsShown and f:IsShown() then
            f:Hide()
            hiddenClutter[f] = true
        end
    end
end

-- Show only what HideMinimapClutter hid: a button the player or another addon
-- had hidden stays hidden.
local function ShowMinimapClutter()
    for f in pairs(hiddenClutter) do
        f:Show()
    end
    wipe(hiddenClutter)
end

-- Drag support
local function EnableDrag()
    if not savedScripts then
        savedScripts = {
            movable = Minimap:IsMovable(),
            OnDragStart = Minimap:GetScript("OnDragStart"),
            OnDragStop = Minimap:GetScript("OnDragStop"),
            OnUpdate = Minimap:GetScript("OnUpdate"),
        }
    end
    Minimap:SetMovable(true)
    Minimap:RegisterForDrag("LeftButton")
    -- The inner OnUpdate deliberately re-reads cursor position and UI scale
    -- every frame and shadows the outer cx/cy/s -- it has to, since the whole
    -- point is that the cursor moved. luacheck flags the shadowing; it is
    -- correct. DisableDrag() below tears this OnUpdate down again, and must
    -- keep doing so or it runs forever after farm mode is switched off.
    Minimap:SetScript("OnDragStart", function(self)
        local cx, cy = GetCursorPosition()
        local s = UIParent:GetEffectiveScale()
        self._dragOffX = cx / s - db.xOffset
        self._dragOffY = cy / s - db.yOffset
        self._dragging = true
        self:SetScript("OnUpdate", function(self)
            if not self._dragging then return end
            local cx, cy = GetCursorPosition()
            local s = UIParent:GetEffectiveScale()
            local nx = cx / s - self._dragOffX
            local ny = cy / s - self._dragOffY
            self:ClearAllPoints()
            self:SetPoint("CENTER", UIParent, "CENTER", nx, ny)
        end)
    end)
    Minimap:SetScript("OnDragStop", function(self)
        self._dragging = false
        self:SetScript("OnUpdate", nil)
        local cx, cy = GetCursorPosition()
        local s = UIParent:GetEffectiveScale()
        db.xOffset = cx / s - self._dragOffX
        db.yOffset = cy / s - self._dragOffY
        self:ClearAllPoints()
        self:SetPoint("CENTER", UIParent, "CENTER", db.xOffset, db.yOffset)
        DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00FarmMode:|r Position saved (" .. math.floor(db.xOffset + 0.5) .. ", " .. math.floor(db.yOffset + 0.5) .. ")")
    end)
end

local function DisableDrag()
    Minimap._dragging = false
    if not savedScripts then return end -- drag was never enabled: nothing to undo
    Minimap:RegisterForDrag()
    Minimap:SetMovable(savedScripts.movable)
    Minimap:SetScript("OnUpdate", savedScripts.OnUpdate)
    Minimap:SetScript("OnDragStart", savedScripts.OnDragStart)
    Minimap:SetScript("OnDragStop", savedScripts.OnDragStop)
    savedScripts = nil
end

-- Toggle
local function SaveMinimapPosition()
    local point, relativeTo, relativePoint, x, y = Minimap:GetPoint()
    originalPoint = {
        point = point or "TOPRIGHT",
        relativeTo = relativeTo or UIParent,
        relativePoint = relativePoint or "TOPRIGHT",
        x = x or -10,
        y = y or -10,
    }
    originalZoom = Minimap:GetZoom()
    originalScale = Minimap:GetScale()
    originalAlpha = Minimap:GetAlpha()
end

local function RestoreMinimapPosition()
    Minimap:ClearAllPoints()
    Minimap:SetPoint(
        originalPoint.point or "TOPRIGHT",
        originalPoint.relativeTo or UIParent,
        originalPoint.relativePoint or "TOPRIGHT",
        originalPoint.x or -10,
        originalPoint.y or -10
    )
end

local function FarmOn()
    if InCombatLockdown() then
        DEFAULT_CHAT_FRAME:AddMessage("|cffff6600FarmMode:|r Cannot toggle during combat.")
        return
    end
    SaveMinimapPosition()
    Minimap:ClearAllPoints()
    Minimap:SetPoint("CENTER", UIParent, "CENTER", db.xOffset, db.yOffset)
    Minimap:SetScale(db.scale)
    pcall(Minimap.SetZoom, Minimap, db.zoom)
    Minimap:SetAlpha(db.opacity / 100)
    if db.draggable then EnableDrag() end
    if db.hideClutter then HideMinimapClutter() end
    farming = true
    DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00FarmMode:|r On - Minimap centered and enlarged." ..
        (db.draggable and " Drag to reposition." or ""))
end

local function FarmOff()
    if InCombatLockdown() then
        DEFAULT_CHAT_FRAME:AddMessage("|cffff6600FarmMode:|r Cannot toggle during combat.")
        return
    end
    DisableDrag()
    ShowMinimapClutter()
    RestoreMinimapPosition()
    Minimap:SetScale(originalScale or 1)
    pcall(Minimap.SetZoom, Minimap, originalZoom or 3)
    Minimap:SetAlpha(originalAlpha or 1)
    farming = false
    DEFAULT_CHAT_FRAME:AddMessage("|cffff6600FarmMode:|r Off")
end

function FarmMode_Toggle()
    if farming then FarmOff() else FarmOn() end
end

----------------------------------------------------------------
-- ElvUI-style Options Panel
----------------------------------------------------------------
local function CreateOptions()
    local panel = CreateFrame("Frame", "FarmModeOptions", UIParent)
    panel.name = addonName

    -- Color palette
    local C_ACCENT  = {0.00, 0.70, 1.00}
local C_TRACK   = {0.12, 0.12, 0.12}
    local C_EDITBG  = {0.08, 0.08, 0.08}
    local C_HOVER   = {0.25, 0.25, 0.25}

    -- Panel background
    local panelBg = panel:CreateTexture(nil, "BACKGROUND")
    panelBg:SetAllPoints()
    panelBg:SetColorTexture(0.05, 0.05, 0.05, 0.9)

    --------------------------------------------------------
    -- Helpers
    --------------------------------------------------------
    local function AddBorder(f)
        local t
        t = f:CreateTexture(nil, "OVERLAY", nil, 7)
        t:SetPoint("TOPLEFT", -1, 1)
        t:SetPoint("TOPRIGHT", 1, 1)
        t:SetHeight(1)
        t:SetColorTexture(0, 0, 0, 1)

        t = f:CreateTexture(nil, "OVERLAY", nil, 7)
        t:SetPoint("BOTTOMLEFT", -1, -1)
        t:SetPoint("BOTTOMRIGHT", 1, -1)
        t:SetHeight(1)
        t:SetColorTexture(0, 0, 0, 1)

        t = f:CreateTexture(nil, "OVERLAY", nil, 7)
        t:SetPoint("TOPLEFT", -1, 1)
        t:SetPoint("BOTTOMLEFT", -1, -1)
        t:SetWidth(1)
        t:SetColorTexture(0, 0, 0, 1)

        t = f:CreateTexture(nil, "OVERLAY", nil, 7)
        t:SetPoint("TOPRIGHT", 1, 1)
        t:SetPoint("BOTTOMRIGHT", 1, -1)
        t:SetWidth(1)
        t:SetColorTexture(0, 0, 0, 1)
    end

    -- ElvUI-style slider: label above, thin track, min/max flanking, editbox below, mouse wheel
    local function MakeSlider(anchor, yOff, labelText, minVal, maxVal, step, fmt, wheelStep)
        -- Wrapper frame for anchor chain (encompasses label + track + editbox)
        local wrap = CreateFrame("Frame", nil, panel)
        wrap:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, yOff)
        wrap:SetSize(270, 48)

        -- Label centered above track
        local label = wrap:CreateFontString(nil, "OVERLAY")
        label:SetFont("Fonts\\FRIZQT__.TTF", 11, "")
        label:SetTextColor(C_ACCENT[1], C_ACCENT[2], C_ACCENT[3])
        label:SetPoint("TOP", wrap, "TOP", 0, 0)
        label:SetText(labelText)

        -- Min / max labels (positioned after slider creation)
        local minLbl = wrap:CreateFontString(nil, "OVERLAY")
        minLbl:SetFont("Fonts\\FRIZQT__.TTF", 10, "")
        minLbl:SetTextColor(0.5, 0.5, 0.5)

        local maxLbl = wrap:CreateFontString(nil, "OVERLAY")
        maxLbl:SetFont("Fonts\\FRIZQT__.TTF", 10, "")
        maxLbl:SetTextColor(0.5, 0.5, 0.5)

        if step >= 1 then
            minLbl:SetText(tostring(math.floor(minVal)))
            maxLbl:SetText(tostring(math.floor(maxVal)))
        else
            minLbl:SetText(string.format("%.1f", minVal))
            maxLbl:SetText(string.format("%.1f", maxVal))
        end

        -- Thin slider track
        local s = CreateFrame("Slider", nil, wrap)
        s:SetPoint("TOP", label, "BOTTOM", 0, -4)
        s:SetSize(180, 6)
        s:SetOrientation("HORIZONTAL")
        s:SetMinMaxValues(minVal, maxVal)
        s:SetValueStep(step)
        if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(false) end
        s:EnableMouse(true)
        s:EnableMouseWheel(true)

        local bg = s:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(C_TRACK[1], C_TRACK[2], C_TRACK[3], 1)
        AddBorder(s)

        -- Anchor min/max labels to track
        minLbl:SetPoint("RIGHT", s, "LEFT", -6, 0)
        maxLbl:SetPoint("LEFT", s, "RIGHT", 6, 0)

        -- Small square thumb
        s:SetThumbTexture("Interface\\Buttons\\WHITE8x8")
        local thumb = s:GetThumbTexture()
        thumb:SetVertexColor(C_ACCENT[1], C_ACCENT[2], C_ACCENT[3], 1)
        thumb:SetSize(10, 12)

        -- Editbox centered below track
        local eb = CreateFrame("EditBox", nil, wrap)
        eb:SetPoint("TOP", s, "BOTTOM", 0, -4)
        eb:SetSize(52, 18)
        eb:SetFont("Fonts\\FRIZQT__.TTF", 11, "")
        eb:SetAutoFocus(false)
        eb:SetJustifyH("CENTER")
        eb:SetTextColor(1, 1, 1)

        local eBg = eb:CreateTexture(nil, "BACKGROUND")
        eBg:SetAllPoints()
        eBg:SetColorTexture(C_EDITBG[1], C_EDITBG[2], C_EDITBG[3], 1)
        AddBorder(eb)

        -- Display helper (editbox only, no separate value readout)
        local function Display(value)
            local bare
            if step >= 1 then
                bare = tostring(math.floor(value + 0.5))
            else
                bare = string.format("%." .. math.max(1, math.ceil(-math.log10(step))) .. "f", value)
            end
            if not eb:HasFocus() then eb:SetText(bare) end
        end

        s:SetScript("OnValueChanged", function(self, value)
            if step >= 1 then
                value = math.floor(value + 0.5)
            else
                local m = 1 / step
                value = math.floor(value * m + 0.5) / m
            end
            Display(value)
            if wrap.onChange then wrap.onChange(value) end
        end)

        -- Mouse wheel support
        local wStep = wheelStep or step
        s:SetScript("OnMouseWheel", function(self, delta)
            local val = self:GetValue() + (delta * wStep)
            val = math.max(minVal, math.min(maxVal, val))
            self:SetValue(val)
        end)

        eb:SetScript("OnEnterPressed", function(self)
            local v = tonumber(self:GetText())
            if v then
                v = math.max(minVal, math.min(maxVal, v))
                if step >= 1 then
                    v = math.floor(v / step + 0.5) * step
                else
                    local m = 1 / step
                    v = math.floor(v * m + 0.5) / m
                end
                s:SetValue(v)
            else
                Display(s:GetValue())
            end
            self:ClearFocus()
        end)

        eb:SetScript("OnEscapePressed", function(self)
            Display(s:GetValue())
            self:ClearFocus()
        end)

        -- Proxy SetValue / GetValue so callers treat the wrapper like a slider
        function wrap:SetValue(v) s:SetValue(v) end
        function wrap:GetValue() return s:GetValue() end

        return wrap
    end

    -- Styled checkbox
    local function MakeCheck(anchor, yOff, labelText)
        local btn = CreateFrame("Button", nil, panel)
        btn:SetSize(16, 16)
        btn:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, yOff)

        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(C_TRACK[1], C_TRACK[2], C_TRACK[3], 1)
        AddBorder(btn)

        local mark = btn:CreateTexture(nil, "ARTWORK")
        mark:SetPoint("TOPLEFT", 3, -3)
        mark:SetPoint("BOTTOMRIGHT", -3, 3)
        mark:SetColorTexture(C_ACCENT[1], C_ACCENT[2], C_ACCENT[3], 1)
        mark:Hide()

        btn.checked = false

        btn:SetScript("OnClick", function(self)
            self.checked = not self.checked
            if self.checked then mark:Show() else mark:Hide() end
            PlaySound(856)
            if self.onChange then self.onChange(self.checked) end
        end)

        function btn:SetChecked(val)
            self.checked = val and true or false
            if self.checked then mark:Show() else mark:Hide() end
        end
        function btn:GetChecked() return self.checked end

        local label = panel:CreateFontString(nil, "OVERLAY")
        label:SetFont("Fonts\\FRIZQT__.TTF", 11, "")
        label:SetTextColor(0.9, 0.9, 0.9)
        label:SetPoint("LEFT", btn, "RIGHT", 8, 0)
        label:SetText(labelText)

        return btn
    end

    -- Styled button
    local function MakeButton(anchor, yOff, text, width)
        local btn = CreateFrame("Button", nil, panel)
        btn:SetSize(width or 120, 22)
        btn:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, yOff)

        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(C_TRACK[1], C_TRACK[2], C_TRACK[3], 1)
        AddBorder(btn)

        local lbl = btn:CreateFontString(nil, "OVERLAY")
        lbl:SetFont("Fonts\\FRIZQT__.TTF", 11, "")
        lbl:SetPoint("CENTER")
        lbl:SetText(text)
        lbl:SetTextColor(1, 1, 1)

        btn:SetScript("OnEnter", function() bg:SetColorTexture(C_HOVER[1], C_HOVER[2], C_HOVER[3], 1) end)
        btn:SetScript("OnLeave", function() bg:SetColorTexture(C_TRACK[1], C_TRACK[2], C_TRACK[3], 1) end)

        return btn
    end

    --------------------------------------------------------
    -- Layout
    --------------------------------------------------------

    -- Icon
    local icon = panel:CreateTexture(nil, "ARTWORK")
    icon:SetSize(32, 32)
    icon:SetPoint("TOPLEFT", 16, -12)
    icon:SetTexture("Interface\\AddOns\\FarmMode\\media\\textures\\farm_mode_warcraft_64")

    -- Title
    local title = panel:CreateFontString(nil, "OVERLAY")
    title:SetFont("Fonts\\FRIZQT__.TTF", 16, "")
    title:SetTextColor(C_ACCENT[1], C_ACCENT[2], C_ACCENT[3])
    title:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    title:SetText("FarmMode v" .. addonVersion)

    -- Subtitle
    local desc = panel:CreateFontString(nil, "OVERLAY")
    desc:SetFont("Fonts\\FRIZQT__.TTF", 11, "")
    desc:SetTextColor(0.6, 0.6, 0.6)
    desc:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    desc:SetText("Minimap position, scale, and appearance for gathering.")

    -- Thin accent line under header
    local headerLine = panel:CreateTexture(nil, "ARTWORK")
    headerLine:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -6)
    headerLine:SetSize(270, 1)
    headerLine:SetColorTexture(C_ACCENT[1], C_ACCENT[2], C_ACCENT[3], 0.4)

    -- Sliders
    local scaleSlider = MakeSlider(headerLine, -12, "Scale", 1.0, 3.0, 0.05, "%.2f", 0.1)
    scaleSlider.onChange = function(v)
        db.scale = v
        if farming then Minimap:SetScale(v) end
    end

    local zoomSlider = MakeSlider(scaleSlider, -6, "Zoom Level", 0, 5, 1, "%d")
    zoomSlider.onChange = function(v)
        db.zoom = v
        if farming then pcall(Minimap.SetZoom, Minimap, v) end
    end

    local opacitySlider = MakeSlider(zoomSlider, -6, "Opacity", 30, 100, 1, "%d%%", 5)
    opacitySlider.onChange = function(v)
        db.opacity = v
        if farming then Minimap:SetAlpha(v / 100) end
    end

    local xSlider = MakeSlider(opacitySlider, -6, "X Offset  (Left / Right)", -500, 500, 1, "%d", 10)
    xSlider.onChange = function(v)
        db.xOffset = v
        if farming then
            Minimap:ClearAllPoints()
            Minimap:SetPoint("CENTER", UIParent, "CENTER", db.xOffset, db.yOffset)
        end
    end

    local ySlider = MakeSlider(xSlider, -6, "Y Offset  (Down / Up)", -500, 500, 1, "%d", 10)
    ySlider.onChange = function(v)
        db.yOffset = v
        if farming then
            Minimap:ClearAllPoints()
            Minimap:SetPoint("CENTER", UIParent, "CENTER", db.xOffset, db.yOffset)
        end
    end

    -- Checkboxes
    local dragCheck = MakeCheck(ySlider, -4, "Allow dragging minimap in farm mode")
    dragCheck.onChange = function(checked)
        db.draggable = checked
        if farming then
            if checked then EnableDrag() else DisableDrag() end
        end
    end

    local clutterCheck = MakeCheck(dragCheck, -8, "Hide minimap buttons in farm mode")
    clutterCheck.onChange = function(checked)
        db.hideClutter = checked
        if farming then
            if checked then HideMinimapClutter() else ShowMinimapClutter() end
        end
    end

    -- Separator
    local sepLine = panel:CreateTexture(nil, "ARTWORK")
    sepLine:SetPoint("TOPLEFT", clutterCheck, "BOTTOMLEFT", 0, -12)
    sepLine:SetSize(270, 1)
    sepLine:SetColorTexture(0.2, 0.2, 0.2, 1)

    -- Reset button
    local resetBtn = MakeButton(sepLine, -10, "Reset Defaults", 110)
    resetBtn:SetScript("OnClick", function()
        for k, v in pairs(defaults) do db[k] = v end
        scaleSlider:SetValue(db.scale)
        zoomSlider:SetValue(db.zoom)
        opacitySlider:SetValue(db.opacity)
        xSlider:SetValue(db.xOffset)
        ySlider:SetValue(db.yOffset)
        dragCheck:SetChecked(db.draggable)
        clutterCheck:SetChecked(db.hideClutter)
        if farming then
            Minimap:SetScale(db.scale)
            pcall(Minimap.SetZoom, Minimap, db.zoom)
            Minimap:SetAlpha(db.opacity / 100)
            Minimap:ClearAllPoints()
            Minimap:SetPoint("CENTER", UIParent, "CENTER", db.xOffset, db.yOffset)
            if db.draggable then EnableDrag() else DisableDrag() end
            ShowMinimapClutter()
        end
        DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00FarmMode:|r Settings reset to defaults")
    end)

    -- Hint
    local hint = panel:CreateFontString(nil, "OVERLAY")
    hint:SetFont("Fonts\\FRIZQT__.TTF", 10, "")
    hint:SetTextColor(0.4, 0.4, 0.4)
    hint:SetPoint("TOPLEFT", resetBtn, "BOTTOMLEFT", 0, -12)
    hint:SetText("Changes apply live  |  Key Bindings > FarmMode for hotkey")

    local url = panel:CreateFontString(nil, "OVERLAY")
    url:SetFont("Fonts\\FRIZQT__.TTF", 10, "")
    url:SetTextColor(C_ACCENT[1], C_ACCENT[2], C_ACCENT[3], 0.6)
    url:SetPoint("TOPLEFT", hint, "BOTTOMLEFT", 0, -6)
    url:SetText("github.com/paradosi/FarmMode  |  paradosi @ Dreamscythe")

    --------------------------------------------------------
    -- OnShow — sync UI to saved values
    --------------------------------------------------------
    panel:SetScript("OnShow", function()
        scaleSlider:SetValue(db.scale)
        zoomSlider:SetValue(db.zoom)
        opacitySlider:SetValue(db.opacity)
        xSlider:SetValue(db.xOffset)
        ySlider:SetValue(db.yOffset)
        dragCheck:SetChecked(db.draggable)
        clutterCheck:SetChecked(db.hideClutter)
    end)

    --------------------------------------------------------
    -- Register
    --------------------------------------------------------
    if Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, addonName)
        Settings.RegisterAddOnCategory(category)
        settingsCategory = category
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end

    optionsPanel = panel
end

------------------------------------------------------------
-- WoW Forever: point players at FarmMode Forever, once
------------------------------------------------------------
-- FarmMode Forever only runs on WoW Forever, so no other client sees this.
-- Shown once per account, until it is closed; never when FarmMode Forever is
-- already installed. "/farm forever" opens it again.

local FOREVER_URL = "https://www.curseforge.com/wow/addons/farmmode-forever"
local interfaceVersion = select(4, GetBuildInfo())
local isForever = interfaceVersion >= 16000 and interfaceVersion < 17000
local notice

local function Solid(parent, layer, r, g, b, a)
    local t = parent:CreateTexture(nil, layer)
    t:SetColorTexture(r, g, b, a or 1)
    return t
end

local function ShowForeverNotice()
    if notice then
        notice:Show()
        return
    end

    notice = CreateFrame("Frame", "FarmModeForeverNotice", UIParent)
    notice:SetSize(430, 172)
    notice:SetPoint("CENTER", 0, 160)
    notice:SetFrameStrata("DIALOG")
    notice:EnableMouse(true)
    Solid(notice, "BACKGROUND", 0, 0, 0):SetAllPoints()
    local bg = Solid(notice, "BORDER", 0.08, 0.08, 0.08)
    bg:SetPoint("TOPLEFT", 1, -1)
    bg:SetPoint("BOTTOMRIGHT", -1, 1)
    tinsert(UISpecialFrames, "FarmModeForeverNotice")  -- Esc closes it

    local title = notice:CreateFontString(nil, "OVERLAY")
    title:SetFont("Fonts\\FRIZQT__.TTF", 14, "")
    title:SetTextColor(0, 0.7, 1)
    title:SetPoint("TOPLEFT", 16, -14)
    title:SetText("FarmMode has a new version for WoW Forever")

    local text = notice:CreateFontString(nil, "OVERLAY")
    text:SetFont("Fonts\\FRIZQT__.TTF", 12, "")
    text:SetTextColor(0.9, 0.9, 0.9)
    text:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
    text:SetWidth(398)
    text:SetJustifyH("LEFT")
    text:SetText("FarmMode Forever shows more ground, comes in round or square, and handles combat. "
        .. "Install it, then turn this one off: both use /farm.")

    -- Addons can't open a browser, so the link is there to copy
    local link = CreateFrame("EditBox", nil, notice)
    link:SetPoint("TOPLEFT", text, "BOTTOMLEFT", 0, -12)
    link:SetSize(398, 24)
    link:SetFont("Fonts\\FRIZQT__.TTF", 11, "")
    link:SetTextColor(0, 0.7, 1)
    link:SetTextInsets(8, 8, 0, 0)
    link:SetAutoFocus(false)  -- never take the keyboard from someone playing
    Solid(link, "BACKGROUND", 0.15, 0.15, 0.15):SetAllPoints()
    link:SetText(FOREVER_URL)
    link:SetCursorPosition(0)
    link:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
    link:SetScript("OnTextChanged", function(self, userInput)
        if userInput then
            self:SetText(FOREVER_URL)
            self:HighlightText()
        end
    end)
    link:SetScript("OnEscapePressed", function() notice:Hide() end)
    link:SetScript("OnEnterPressed", function() notice:Hide() end)

    local hint = notice:CreateFontString(nil, "OVERLAY")
    hint:SetFont("Fonts\\FRIZQT__.TTF", 10, "")
    hint:SetTextColor(0.5, 0.5, 0.5)
    hint:SetPoint("BOTTOMLEFT", 16, 18)
    hint:SetText("Click the link, then Ctrl+C. This is shown once.")

    local close = CreateFrame("Button", nil, notice)
    close:SetSize(80, 22)
    close:SetPoint("BOTTOMRIGHT", -16, 12)
    Solid(close, "BACKGROUND", 0.15, 0.15, 0.15):SetAllPoints()
    local label = close:CreateFontString(nil, "OVERLAY")
    label:SetFont("Fonts\\FRIZQT__.TTF", 11, "")
    label:SetPoint("CENTER")
    label:SetText("Close")
    close:SetScript("OnClick", function() notice:Hide() end)

    notice:SetScript("OnHide", function(self)
        -- Hiding the whole interface (Alt+Z) also lands here, but leaves the
        -- notice itself shown: that doesn't count as closing it.
        if not self:IsShown() then
            db.foreverNoticeSeen = true
        end
    end)
end

local function MaybeShowForeverNotice()
    if isForever and not db.foreverNoticeSeen and not C_AddOns.DoesAddOnExist("FarmModeForever") then
        ShowForeverNotice()
    end
end

-- Event handler
frame:SetScript("OnEvent", function(self, event, arg1)
    if event == "PLAYER_LOGIN" then
        self:UnregisterEvent("PLAYER_LOGIN")
        C_Timer.After(5, MaybeShowForeverNotice)  -- after the login clutter
        return
    end
    if event == "ADDON_LOADED" and arg1 == addonName then
        InitDB()
        local GetMeta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
        addonVersion = GetMeta(addonName, "Version") or "?"
        CreateOptions()
        self:UnregisterEvent("ADDON_LOADED")
        if isForever then self:RegisterEvent("PLAYER_LOGIN") end
    end
end)

-- Slash command
SLASH_FARMMODE1 = "/farm"
SlashCmdList["FARMMODE"] = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$") or ""
    if msg == "config" or msg == "options" or msg == "settings" then
        if Settings and Settings.OpenToCategory and settingsCategory then
            Settings.OpenToCategory(settingsCategory:GetID())
        elseif InterfaceOptionsFrame_OpenToCategory and optionsPanel then
            InterfaceOptionsFrame_OpenToCategory(optionsPanel)
            InterfaceOptionsFrame_OpenToCategory(optionsPanel)
        end
        return
    end
    if isForever and msg == "forever" then
        ShowForeverNotice()
        return
    end
    FarmMode_Toggle()
end
