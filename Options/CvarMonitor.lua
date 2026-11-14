-------------------------------------------------------------------------------
-- DynamicCam Options - CVar Monitoring
-- Hooks into Blizzard CVars and settings panel to enforce DynamicCam behavior
-------------------------------------------------------------------------------

local L = LibStub("AceLocale-3.0"):GetLocale("DynamicCam")

assert(DynamicCam)


-------------------------------------------------------------------------------
-- Disable mouse look slider and motion sickness options
-- and leave a tooltip note in the default UI settings.
-------------------------------------------------------------------------------

-- The rows of the settings list are pooled frames, which Blizzard reuses for other settings
-- while scrolling and switching categories. Anything we write into them taints them, and the
-- next setting using such a frame is initialised in tainted execution: its slider is then
-- blocked from setting its cvar in combat, and settings whose state depends on a protected
-- function (like the Discord voice settings) raise ADDON_ACTION_FORBIDDEN while scrolling.
-- So we only call widget methods on them and hook their scripts instead of replacing them,
-- which leaves no trace in their Lua tables. In particular, we must not use the slider's own
-- SetEnabled, which stores the state in a field. Blizzard reinitialises a reused frame
-- completely, so nothing has to be undone when a frame moves on to another setting.

local hookedFrames = {}

-- condition: optional function; the note is only added while it returns true.
local function AddTooltipNote(row, frame, label, title, text, condition)
  if hookedFrames[frame] then return end
  hookedFrames[frame] = true
  frame:HookScript("OnEnter", function()
    -- The frame may have moved on to another setting since.
    if row.Text:GetText() ~= label then return end
    if condition and not condition() then return end
    SettingsTooltip:AddLine(" ")
    SettingsTooltip:AddLine("|cFFFF0000" .. title .. "|r", _, _, _, true)
    SettingsTooltip:AddLine(text, _, _, _, true)
    SettingsTooltip:Show()
  end)
end

-- What the slider's SetEnabled(false) does, minus the field.
local function DisableSlider(sliderWithSteppers)
  sliderWithSteppers.Slider:SetEnabled(false)
  sliderWithSteppers.Slider.Thumb:SetAlpha(0.7)
  local r, g, b = GRAY_FONT_COLOR:GetRGB()
  sliderWithSteppers.LeftText:SetVertexColor(r, g, b)
  sliderWithSteppers.RightText:SetVertexColor(r, g, b)
  sliderWithSteppers.TopText:SetVertexColor(r, g, b)
  sliderWithSteppers.MinText:SetVertexColor(r, g, b)
  sliderWithSteppers.MaxText:SetVertexColor(r, g, b)
  for _, stepper in ipairs({ sliderWithSteppers.Back, sliderWithSteppers.Forward }) do
    stepper:SetEnabled(false)
    -- The classic slider does not fade its steppers out, and would not fade them back in either.
    if sliderWithSteppers.IsSliderEnabled then
      stepper:SetAlpha(0.5)
      stepper:DesaturateHierarchy(1)
    end
  end
end

-- What the checkbox row's EvaluateState does (Checkbox:SetEnabled plus DisplayEnabled).
-- Unlike the mouse look slider, the motion sickness checkbox is only disabled at times, so we
-- also have to undo this ourselves. We remember which checkboxes we disabled here rather than
-- in a field of theirs. An entry going stale when Blizzard reuses the frame for another setting
-- does no harm, because we only ever look it up for the motion sickness checkbox.
local disabledCheckboxes = {}
local function SetCheckboxRowEnabled(row, checkbox, enabled)
  checkbox:SetEnabled(enabled)
  local color = enabled and NORMAL_FONT_COLOR or GRAY_FONT_COLOR
  row.Text:SetTextColor(color:GetRGB())
  row:DesaturateHierarchy(enabled and 0 or 1)
  disabledCheckboxes[checkbox] = not enabled or nil
end

hooksecurefunc(SettingsPanel.Container.SettingsList.ScrollBox, "Update", function()

  -- Both settings can also turn up among the search results.
  local category = SettingsPanel.Container.SettingsList.Header.Title:GetText()
  if category ~= CONTROLS_LABEL and category ~= ACCESSIBILITY_GENERAL_LABEL and category ~= SETTINGS_SEARCH_RESULTS then return end

  for _, row in ipairs({ SettingsPanel.Container.SettingsList.ScrollBox.ScrollTarget:GetChildren() }) do
    local label = row.Text and row.Text:GetText()

    -- ###################### Mouse ######################
    if label == MOUSE_LOOK_SPEED and row.SliderWithSteppers then

      -- Got to make sure, the slider stays disabled.
      if row.SliderWithSteppers.Slider:IsEnabled() then
        DisableSlider(row.SliderWithSteppers)
      end
      AddTooltipNote(row, row.SliderWithSteppers.Slider, label, L["Disabled"], L["Your DynamicCam addon lets you adjust horizontal and vertical mouse look speed individually! Just go to the \"Mouse Look\" settings of DynamicCam to make the adjustments there."])


    -- ###################### Motion Sickness ######################
    elseif label == MOTION_SICKNESS_CHECKBOX then

      -- Retail got rid of the drop down and only uses a single checkbox now. Which cvars it
      -- sets, and why its checked state cannot be honoured while shoulder offset, enemy target
      -- focus or head tracking is in use, is explained at "Motion Sickness" further below.
      -- Only then we disable it, and the tooltip says why.

      -- Renamed to "Checkbox" in 11.0.0.
      local checkbox = row.Checkbox or row.CheckBox
      if checkbox then
        if DynamicCam:IsMotionSicknessCheckboxBlocked() then
          if checkbox:IsEnabled() then
            SetCheckboxRowEnabled(row, checkbox, false)
          end
        elseif disabledCheckboxes[checkbox] then
          SetCheckboxRowEnabled(row, checkbox, true)
        end

        AddTooltipNote(row, checkbox, label, L["Disabled"],
          L["The \"%s\" setting is disabled by DynamicCam, while you are using horizontal offset, enemy target focus or head tracking."]:format(MOTION_SICKNESS_CHECKBOX),
          function() return DynamicCam:IsMotionSicknessCheckboxBlocked() end)
      end
    end
  end

end)


-------------------------------------------------------------------------------
-- CVar Hooks - Monitor and enforce DynamicCam-related CVars
-------------------------------------------------------------------------------

-- Remember which view is active and which as been reset,
-- so when the user activates cameraSmoothStyle, we only reset to view 1 once.
local viewIsActive = {[1] = nil, [2] = nil, [3] = nil, [4] = nil, [5] = nil,}
local viewIsReset = {[1] = nil, [2] = nil, [3] = nil, [4] = nil, [5] = nil,}
hooksecurefunc("SetView", function(view)
  for i = 1, 5 do
    if i == tonumber(view) then
      viewIsActive[i] = true
    else
      viewIsActive[i] = false
    end
  end
end)
hooksecurefunc("SaveView", function(view) viewIsReset[tonumber(view)] = false end)
hooksecurefunc("ResetView", function(view) viewIsReset[tonumber(view)] = true end)

local validValuesCameraView = {[1] = true, [2] = true, [3] = true, [4] = true, [5] = true,}

-- ###################### Motion Sickness ######################
--
-- Two cvars stop several ActionCam features from taking effect (found by testing on retail and
-- WoW Forever in November 2026; target focus on NPCs is affected by neither):
--
--   CameraKeepCharacterCentered = 1      blocks shoulder offset, pitch, enemy target focus
--                                        and head tracking
--   CameraReduceUnexpectedMovement = 1   blocks shoulder offset, enemy target focus and
--                                        head tracking (but not pitch)
--
-- Bizarrely, since 11.0.2 Blizzard's "Motion Sickness" checkbox only ever writes one of two
-- combinations, each blocking at least three of these features:
--
--   checked     CameraKeepCharacterCentered = 0, CameraReduceUnexpectedMovement = 1
--   unchecked   CameraKeepCharacterCentered = 1, CameraReduceUnexpectedMovement = 0
--               (which are also the defaults)
--
-- So clicking it never gets you to both being 0, the only state in which all features work.
-- The checkbox displays that state as unchecked, though.
--
-- While a feature is in use, we suppress each cvar blocking it, and restore the user's value when
-- no such feature is in use any more. Seen from the checkbox:
--   - Unchecked is always honoured, because what we make of it (both 0) is displayed as unchecked
--     as well. So suppressing CameraKeepCharacterCentered can happen silently.
--   - Checked is fine for pitch, which only needs CameraKeepCharacterCentered = 0. But while
--     shoulder offset, enemy target focus or head tracking is in use, checked cannot be honoured.
--     Then we disable the checkbox (see the settings panel hook above), and warn when
--     CameraReduceUnexpectedMovement is set to 1 nonetheless (console, other addons).
--
-- WoW Forever's Gamepad UI forces its own values, which needs different handling (see below).

local function ShoulderOffsetInUse()
  -- We check the configured value as well as the current cvar: with "according to zoom level"
  -- the cvar may momentarily be 0, and while easing out of a situation with an offset into one
  -- without, the configured value already is 0 while the offset is still visible.
  if (tonumber(GetCVar("test_cameraOverShoulder")) or 0) ~= 0 then return true end
  if not DynamicCam.db then return false end
  return DynamicCam:GetSettingsValue(DynamicCam.currentSituationID, "cvars", "test_cameraOverShoulder") ~= 0
end

local function DynamicPitchInUse()
  return tonumber(GetCVar("test_cameraDynamicPitch")) == 1
end

local function EnemyTargetFocusInUse()
  return tonumber(GetCVar("test_cameraTargetFocusEnemyEnable")) == 1
end

local function HeadTrackingInUse()
  return (tonumber(GetCVar("test_cameraHeadMovementStrength")) or 0) > 0
end

-- Which features each motion sickness cvar blocks (see above).
local blockedFeatures = {
  CameraKeepCharacterCentered    = { ShoulderOffsetInUse, DynamicPitchInUse, EnemyTargetFocusInUse, HeadTrackingInUse },
  CameraReduceUnexpectedMovement = { ShoulderOffsetInUse, EnemyTargetFocusInUse, HeadTrackingInUse },
}

-- The cvars switching these features, whose changes have to be monitored.
local featureCvars = {
  test_cameraOverShoulder = true,
  test_cameraDynamicPitch = true,
  test_cameraTargetFocusEnemyEnable = true,
  test_cameraHeadMovementStrength = true,
}

-- Where we remember the user's own value of each motion sickness cvar, to restore it.
local userValueKeys = {
  CameraKeepCharacterCentered    = "userCameraKeepCharacterCentered",
  CameraReduceUnexpectedMovement = "userCameraReduceUnexpectedMovement",
}

local function NeedsSuppression(cvar)
  for _, InUse in ipairs(blockedFeatures[cvar]) do
    if InUse() then return true end
  end
  return false
end

-- Whether the checked state of the Motion Sickness checkbox is currently impossible.
-- (See the settings panel hook above.)
function DynamicCam:IsMotionSicknessCheckboxBlocked()
  return NeedsSuppression("CameraReduceUnexpectedMovement")
end

-- Only for CameraReduceUnexpectedMovement. Unchecking the Motion Sickness checkbox sets
-- CameraKeepCharacterCentered = 1, and what we turn that into looks just as unchecked (see
-- above). Warning about it would only confuse.
local function PrintSuppressionWarning(cvar)
  if cvar ~= "CameraReduceUnexpectedMovement" then return end
  print("|cFFFF0000" .. L["While you are using horizontal offset, enemy target focus or head tracking, DynamicCam prevents %s!"]:format(cvar) .. "|r")
end


-- WoW Forever's Gamepad UI (Blizzard_Gamepad/Core.lua) sets CameraKeepCharacterCentered = 1 as a
-- temp cvar (and CameraReduceUnexpectedMovement = 0). A temp cvar shadows the stored value,
-- which is all that SetCVar changes, so suppressing the stored value has no effect while it is
-- in place. So while the Gamepad UI is active, we override the temp cvar itself while any of the
-- blocked features is in use, and hand Blizzard's value back when none is. We leave the stored
-- values alone: they are the user's own settings for mouse and keyboard, and in gamepad mode
-- GetCVar returns the temp values instead, which must not end up there.
-- (The Motion Sickness checkbox writes stored values, so it has no effect in the Gamepad UI
-- anyway. Switching the Gamepad UI on or off always reloads the UI.)
function DynamicCam:IsGamepadUI()
  return C_InputInterfaceStyle ~= nil and Enum.InputDeviceInterfaceType ~= nil
    and C_InputInterfaceStyle.GetCurrentStyle() == Enum.InputDeviceInterfaceType.Gamepad
end

-- Blizzard's temp value while we override it, nil otherwise.
local gamepadUITempValue = nil
-- Set during our own SetTempCVar calls, which the hook below must ignore.
local settingGamepadUITemp = false

local function SetGamepadUITemp(value)
  settingGamepadUITemp = true
  C_CVar.SetTempCVar("CameraKeepCharacterCentered", value)
  settingGamepadUITemp = false
end

local function UpdateGamepadUICharacterCentered()
  if NeedsSuppression("CameraKeepCharacterCentered") then
    if not gamepadUITempValue and GetCVar("CameraKeepCharacterCentered") ~= "0" then
      gamepadUITempValue = GetCVar("CameraKeepCharacterCentered")
      SetGamepadUITemp("0")
    end
  elseif gamepadUITempValue then
    SetGamepadUITemp(gamepadUITempValue)
    gamepadUITempValue = nil
  end
end


-- We may have no stored value, if the cvar was never switched on while we were watching.
local function RestoreMotionSicknessCvar(cvar, userValue)
  if not userValue or userValue == GetCVar(cvar) then return end
  -- print("|cFF00FF00Restoring", cvar, "|r")
  SetCVar(cvar, userValue, "DynamicCam")
end

-- Suppress or restore one motion sickness cvar (mouse and keyboard UI).
local function EnforceMotionSicknessCvar(cvar, warn)
  if NeedsSuppression(cvar) then
    if tonumber(GetCVar(cvar)) == 1 then
      -- We used to assert here that we had stored this value before. But the cvar can also
      -- be changed without going through SetCVar (console command, or another addon calling
      -- C_CVar.SetCVar directly), so our stored value may be out of date. Whatever is set
      -- right before we override it is by definition what we have to restore afterwards.
      DynamicCam[userValueKeys[cvar]] = GetCVar(cvar)
      if warn then PrintSuppressionWarning(cvar) end
      SetCVar(cvar, false, "DynamicCam")
    end
  else
    RestoreMotionSicknessCvar(cvar, DynamicCam[userValueKeys[cvar]])
  end
end

-- Bring both motion sickness cvars in line with the features currently in use.
-- warn: print a warning if a cvar has to be suppressed (used at start-up).
function DynamicCam:EnforceMotionSicknessCvars(warn)
  if self:IsGamepadUI() then
    UpdateGamepadUICharacterCentered()
  else
    EnforceMotionSicknessCvar("CameraKeepCharacterCentered", warn)
    EnforceMotionSicknessCvar("CameraReduceUnexpectedMovement", warn)
  end
end

-- Blizzard sets its temp value whenever the Gamepad UI initialises, which may be before or after
-- our own start-up check. If it comes after (or ever again), it replaces our override.
if C_CVar.SetTempCVar and C_CVar.RemoveTempCVar then
  hooksecurefunc(C_CVar, "SetTempCVar", function(cvar)
    if cvar ~= "CameraKeepCharacterCentered" or settingGamepadUITemp then return end
    gamepadUITempValue = nil
    if DynamicCam:IsGamepadUI() then UpdateGamepadUICharacterCentered() end
  end)
  hooksecurefunc(C_CVar, "RemoveTempCVar", function(cvar)
    if cvar == "CameraKeepCharacterCentered" then gamepadUITempValue = nil end
  end)
end


hooksecurefunc("SetCVar", function(cvar, value, flag)
  -- print(cvar, value, flag)

  -- Only the corrective calls below carry this flag. Everything else DynamicCam sets goes
  -- through here unflagged on purpose, because applying a situation has to be monitored too.
  if flag == "DynamicCam" then return end

  -- Depending on the caller, value may be a boolean, a number or a string.
  -- We normalise it once, so the checks below do not have to cope with all three.
  local numericValue
  if type(value) == "boolean" then
    numericValue = value and 1 or 0
  else
    numericValue = tonumber(value)
  end

  -- Automatically undo forbidden motion sickness settings.
  if cvar == "CameraKeepCharacterCentered" or cvar == "CameraReduceUnexpectedMovement" then
    -- In the Gamepad UI this only changed the stored value, which the temp value shadows there,
    -- and GetCVar would give us the temp value instead of the user's (see above).
    if DynamicCam:IsGamepadUI() then return end

    -- Remember what the user setup. We use GetCVar instead of value, because it returns 0/1 instead of false/true.
    DynamicCam[userValueKeys[cvar]] = GetCVar(cvar)

    if numericValue == 1 and NeedsSuppression(cvar) then
      PrintSuppressionWarning(cvar)
      SetCVar(cvar, false, "DynamicCam")
    end


  -- If necessary, prevent motion sickness, and restore it when no longer necessary.
  elseif featureCvars[cvar] then
    DynamicCam:EnforceMotionSicknessCvars()


  -- https://github.com/Mpstark/DynamicCam/issues/40
  elseif cvar == "cameraView" and not validValuesCameraView[numericValue] then
    print("|cFFFF0000" .. L["cameraView=%s prevented by DynamicCam!"]:format(tostring(value)) .. "|r")
    SetCVar("cameraView", GetCVarDefault("cameraView"), "DynamicCam")

  -- Switch to a default view, if user switches to cameraSmoothStyle.
  elseif cvar == "cameraSmoothStyle" and numericValue ~= 0 then
    -- The order (first reset then set) is important, because if you are already
    -- in view 1 and do a reset, it also sets the view. If this is followed by
    -- another setView, you get an undesired instant view switch.
    if not viewIsReset[1] then ResetView(1) end
    if not viewIsActive[1] then SetView(1) end
  end

end)
