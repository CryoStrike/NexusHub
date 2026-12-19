--[[
	NEXUS HUB  -  hub.lua      (what the hub does + its UI)

	Loaded by init.lua, which hands over three things:
		Nexus     the UI library (NexusUI, Library.lua)
		Language  the texts      (languages.lua)
		Config    { Name, Subtitle, Icon, Assets }   shared settings from init.lua

	This file has two parts:
		1. FEATURES    what the hub actually does (aimbot, fly, invisible, auto farm, ESP, teleport ...)
		2. CATEGORIES  the UI: one function per category + the CATEGORIES list at the bottom

	HOW TO EDIT
		Add a button / slider / toggle ...  open that category's function (buildCombat, buildFarm ...)
		                                    and add a  tab:AddButton({ ... })  line.
		Add a category ..................... 1. write a  local function buildMyCategory(tab) ... end
		                                     2. add one line for it in the CATEGORIES list
		                                     3. add its name to languages.lua:  tab_mycategory = "My Category"
		Remove / reorder a category ........ delete or move its line in the CATEGORIES list
		Change a category icon ............. the  icon  field in CATEGORIES (file name in NexusUI/assets/icons/)
		Change window size, resizing ....... the CreateWindow options in Hub.Build (bottom of this file)
		Change a visible text .............. languages.lua  (every text is  tr("key"))
]]

local Nexus, Language, Config = ...
local tr = Language.tr

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")
local Workspace = game:GetService("Workspace")
local lp = Players.LocalPlayer

local Hub = {}

--------------------------------------------------------------- Settings
local ACCENTS = {
	Cyan = Color3.fromRGB(0, 224, 255), Violet = Color3.fromRGB(150, 110, 255),
	Emerald = Color3.fromRGB(40, 210, 140), Crimson = Color3.fromRGB(255, 80, 100), Gold = Color3.fromRGB(230, 190, 100),
	Red = Color3.fromRGB(255, 50, 50), Blue = Color3.fromRGB(50, 100, 255), Green = Color3.fromRGB(50, 255, 50),
}
local ACCENT_NAMES = { "Cyan", "Violet", "Emerald", "Crimson", "Gold", "Red", "Blue", "Green" }
Hub.Accent = ACCENTS.Cyan -- accent used by the loading screen (init.lua) and by the first window

-- Kept across rebuilds (a language change rebuilds the window and must not reset these)
local state = {
	toggleKey = Enum.KeyCode.RightShift,
	accentName = "Cyan",
	fov = 70, fovTouched = false,
	antiAfkEnabled = true,
	selectedTarget = nil,

	-- Character
	walkSpeed = 16, walkSpeedActive = false,
	jumpPower = 50, jumpPowerActive = false,
	flyEnabled = false, flySpeed = 50, flyPose = false, flyTwoArms = false,
	noclipEnabled = false, infJumpEnabled = false,
	invisibleEnabled = false, invisibleDepth = 200000, ghostAlpha = 0.5, revealKey = Enum.KeyCode.R,

	-- Combat / Troll / Farm / TP
	aimbotEnabled = false, aimbotRange = 250,
	flingEnabled = false, killAllEnabled = false,
	autoFarm = false, farmMethod = "Nearest Coin", farmSpeed = 20, farmOffset = 1, farmStay = 0.4,
	autoGrabGun = false,

	-- Visuals
	espEnabled = false,
	colorMurderer = Color3.fromRGB(255, 50, 50),
	colorSheriff = Color3.fromRGB(50, 100, 255),
	colorInnocent = Color3.fromRGB(50, 255, 50),

	-- Keybinds (nil = not set)
	keyGrabGun = nil, keyInfJump = nil, keyFly = nil, keyWalkSpeed = nil, keyNoclip = nil, keyJumpPower = nil,
}

local Window         -- the current hub window
local rebuilding = false
local running = false -- true while the features below are active

--------------------------------------------------------------- Tab icons
-- White PNGs from NexusUI/assets/icons/ (NEXUS tints them: grey, or the accent colour when selected).
-- Downloading them needs writefile + isfile + getcustomasset. Without those the tabs are text-only.
-- To use Roblox images instead, make icon() return "rbxassetid://<image id>".
local CAN_ICON = writefile ~= nil and isfile ~= nil and getcustomasset ~= nil
if not CAN_ICON then
	warn("[NEXUS] this executor lacks writefile/isfile/getcustomasset: tab icons are off (use rbxassetid:// icons instead).")
end
local function icon(name)
	if CAN_ICON and name then return Config.Assets .. "assets/icons/" .. name .. ".png" end
	return nil
end

local function notify(title, content, kind)
	if Window then Window:Notify({ Title = title, Content = content, Type = kind or "Info", Duration = 3 }) end
end

--==============================================================================
--  1. FEATURES
--==============================================================================
local connections = {}
local session = 0             -- bumped on every start; background loops stop when it changes
local antiAfkConnection
local espHighlights = {}
local farmLive = false        -- the auto farm currently holds the character
local originals = {}          -- game values to give back when the hub is unloaded
local targetDropdowns = {}    -- every "Select Target" dropdown of the current window
local refs = {}               -- UI elements that key presses keep in sync (walk, jump, fly, noclip, infjump)
local setters = {}            -- feature name -> function(on) that applies it

local function connect(signal, fn)
	local c = signal:Connect(fn)
	table.insert(connections, c)
	return c
end

-- Runs fn every `delay` seconds until the hub is unloaded.
local function loop(delay, fn)
	local mine = session
	task.spawn(function()
		while running and session == mine do
			task.wait(delay)
			if not (running and session == mine) then break end
			local ok, err = pcall(fn)
			if not ok then warn("[NEXUS] " .. tostring(err)) end
		end
	end)
end

local function getHumanoid()
	local char = lp.Character
	return char and char:FindFirstChildOfClass("Humanoid") or nil
end

local function getRootPart()
	local char = lp.Character
	return char and char:FindFirstChild("HumanoidRootPart") or nil
end

local function getParts()
	local char = lp.Character
	return char, getRootPart(), getHumanoid()
end

local walkApplied, jumpApplied = false, false
local function applyCharacterStats()
	local hum = getHumanoid()
	if not hum then return end
	if state.walkSpeedActive then
		hum.WalkSpeed = state.walkSpeed
		walkApplied = true
	elseif walkApplied then
		hum.WalkSpeed = originals.walkSpeed or 16
		walkApplied = false
	end
	if state.jumpPowerActive then
		jumpApplied = true
		if hum.UseJumpPower == false then hum.JumpHeight = state.jumpPower / 5 else hum.JumpPower = state.jumpPower end
	elseif jumpApplied then
		jumpApplied = false
		if hum.UseJumpPower == false then hum.JumpHeight = originals.jumpHeight or 7.2 else hum.JumpPower = originals.jumpPower or 50 end
	end
end

local function setAntiAfk(enabled)
	if enabled and not antiAfkConnection then
		antiAfkConnection = lp.Idled:Connect(function()
			if state.antiAfkEnabled then
				VirtualUser:CaptureController()
				VirtualUser:ClickButton2(Vector2.new())
			end
		end)
	elseif not enabled and antiAfkConnection then
		antiAfkConnection:Disconnect()
		antiAfkConnection = nil
	end
end

-- Names of the other players in the server (sorted). `leaving` is a player that is about to go.
local function getPlayerNames(leaving)
	local names = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= lp and p ~= leaving then table.insert(names, p.Name) end
	end
	table.sort(names)
	return names
end

-- Keep state.selectedTarget valid and every "Select Target" dropdown up to date.
local function refreshTargets(leaving)
	local names = getPlayerNames(leaving)
	local stillThere = false
	for _, n in ipairs(names) do
		if n == state.selectedTarget then stillThere = true end
	end
	if not stillThere then state.selectedTarget = names[1] end -- nil when nobody else is in the server
	for _, dd in ipairs(targetDropdowns) do
		dd:SetOptions(#names > 0 and names or { "None" })
		dd:Set(state.selectedTarget or "None", true)
	end
end

local function targetRoot()
	local target = state.selectedTarget and Players:FindFirstChild(state.selectedTarget)
	local root = target and target.Character and target.Character:FindFirstChild("HumanoidRootPart")
	return target, root
end

---------------------------------------------------------------- Roles + ESP (Murder Mystery 2)
local function getMM2Role(player)
	local char = player.Character
	local backpack = player:FindFirstChild("Backpack")
	if (char and char:FindFirstChild("Knife")) or (backpack and backpack:FindFirstChild("Knife")) then
		return "Murderer"
	end
	if (char and (char:FindFirstChild("Gun") or char:FindFirstChild("Revolver"))) or
	   (backpack and (backpack:FindFirstChild("Gun") or backpack:FindFirstChild("Revolver"))) then
		return "Sheriff"
	end
	return "Innocent"
end

local function clearEsp()
	for _, hl in pairs(espHighlights) do pcall(function() hl:Destroy() end) end
	espHighlights = {}
end

local function updateEsp()
	if not state.espEnabled then return end
	for _, player in ipairs(Players:GetPlayers()) do
		if player ~= lp and player.Character then
			local char = player.Character
			local role = getMM2Role(player)
			local color = state.colorInnocent
			if role == "Murderer" then color = state.colorMurderer
			elseif role == "Sheriff" then color = state.colorSheriff end

			local hl = espHighlights[player]
			if not hl or hl.Parent ~= char then
				if hl then hl:Destroy() end
				hl = Instance.new("Highlight")
				hl.Adornee = char
				hl.OutlineColor = Color3.fromRGB(255, 255, 255)
				hl.Parent = char
				espHighlights[player] = hl
			end
			hl.FillColor = color
		end
	end
end

---------------------------------------------------------------- Noclip
local noclipParts = {} -- parts whose collision we turned off (given back afterwards)
local function restoreCollisions()
	for part in pairs(noclipParts) do
		if part.Parent then part.CanCollide = true end
	end
	noclipParts = {}
end

local function noclipStep()
	if not (state.noclipEnabled or farmLive or state.flingEnabled or state.killAllEnabled) then return end
	local char = lp.Character
	if not char then return end
	for _, part in ipairs(char:GetDescendants()) do
		if part:IsA("BasePart") and part.CanCollide then
			noclipParts[part] = true
			part.CanCollide = false
		end
	end
end

---------------------------------------------------------------- Aimbot (smart role mode)
local function aimbotStep()
	if not state.aimbotEnabled then return end
	local _, myRoot = getParts()
	local camera = Workspace.CurrentCamera
	if not myRoot or not camera then return end

	local myRole = getMM2Role(lp)
	if myRole == "Innocent" then return end

	local closest, shortest = nil, state.aimbotRange
	for _, player in ipairs(Players:GetPlayers()) do
		local char = player.Character
		local hum = char and char:FindFirstChild("Humanoid")
		if player ~= lp and char and char:FindFirstChild("HumanoidRootPart") and hum and hum.Health > 0 then
			local role = getMM2Role(player)
			local pos = char:FindFirstChild("Head") and char.Head.Position or char.HumanoidRootPart.Position
			local dist = (myRoot.Position - pos).Magnitude
			local wanted = ((myRole == "Sheriff" or myRole == "Hero") and role == "Murderer") or (myRole == "Murderer" and role == "Sheriff")
			if wanted and dist <= state.aimbotRange and dist < shortest then
				shortest, closest = dist, pos
			end
		end
	end
	if closest then camera.CFrame = CFrame.new(camera.CFrame.Position, closest) end
end

---------------------------------------------------------------- Invisible (GhostTrick)
-- Each frame the character is moved far below the map for the server, then put back before it is drawn.
local ghostChar, ghostRoot, ghostHum
local savedTransform, savedCamOffset
local currentFade = 0
local cachedParts, cachedTime = {}, 0

local function applyLocalTransparency(value)
	if not ghostChar then return end
	if os.clock() - cachedTime > 1 then
		cachedParts, cachedTime = {}, os.clock()
		for _, d in ipairs(ghostChar:GetDescendants()) do
			if (d:IsA("BasePart") or d:IsA("Decal")) and d.Name ~= "HumanoidRootPart" then
				table.insert(cachedParts, d)
			end
		end
	end
	for _, p in ipairs(cachedParts) do
		if p.Parent then p.LocalTransparencyModifier = value end
	end
end

local function restoreGhostPosition()
	if savedTransform and ghostRoot and ghostRoot.Parent and ghostHum then
		ghostRoot.CFrame = savedTransform
		ghostHum.CameraOffset = savedCamOffset
	end
	savedTransform = nil
end

local function bindGhostCharacter(char)
	restoreGhostPosition()
	ghostChar = char
	ghostRoot = char:WaitForChild("HumanoidRootPart")
	ghostHum = char:WaitForChild("Humanoid")
	cachedParts, cachedTime = {}, 0
	currentFade = 0
end

local function ghostRenderStep(dt)
	restoreGhostPosition()
	local target = state.invisibleEnabled and state.ghostAlpha or 0
	currentFade = currentFade + (target - currentFade) * math.min(1, 8 * dt)
	if math.abs(target - currentFade) < 0.005 then currentFade = target end
	applyLocalTransparency(currentFade)
end

local function ghostHeartbeat()
	if not state.invisibleEnabled or not ghostRoot or not ghostRoot.Parent or not ghostHum or ghostHum.Health <= 0 then return end
	if UserInputService:IsKeyDown(state.revealKey) and not UserInputService:GetFocusedTextBox() then return end

	savedTransform = ghostRoot.CFrame
	savedCamOffset = ghostHum.CameraOffset
	local fake = savedTransform * CFrame.new(0, -state.invisibleDepth, 0)
	ghostHum.CameraOffset = fake:ToObjectSpace(CFrame.new(savedTransform.Position)).Position
	ghostRoot.CFrame = fake
end

---------------------------------------------------------------- Fly
-- Superhero pose: while flying the Motor6D joints are posed by hand (no animation IDs, R6 + R15).
-- Each joint's C0 is offset, and the original C0 is given back when the pose stops.
local motors = {}          -- [joint name without spaces] = { motor = Motor6D, c0 = CFrame }
local poseActive = false

local function capturePose()
	local char, _, hum = getParts()
	if not char then return end
	motors = {}
	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("Motor6D") then
			local key = d.Name:gsub("%s", "")
			motors[key] = { motor = d, c0 = d.C0 }
		end
	end
	-- stop leftover animation tracks so nothing fights the pose
	local animator = hum and hum:FindFirstChildOfClass("Animator")
	if animator then
		for _, track in ipairs(animator:GetPlayingAnimationTracks()) do track:Stop(0.15) end
	end
	poseActive = true
end

local function restorePose()
	for _, m in pairs(motors) do
		if m.motor and m.motor.Parent then m.motor.C0 = m.c0 end
	end
	motors = {}
	poseActive = false
end

local function setJoint(name, rot)
	local m = motors[name]
	if m and m.motor.Parent then
		m.motor.C0 = CFrame.new(m.c0.Position) * rot * m.c0.Rotation
	end
end

local function lerpNum(a, b, t) return a + (b - a) * t end

-- p: 0 = relaxed hover, 1 = full Superman pose
local function applyPose(p)
	local A = CFrame.Angles
	local side = math.rad(32)
	local rArm = A(lerpNum(0, math.rad(175), p), 0, 0) * A(0, 0, lerpNum(side, 0.05, p))
	local lArm
	if state.flyTwoArms then
		lArm = A(lerpNum(0, math.rad(175), p), 0, 0) * A(0, 0, lerpNum(-side, -0.05, p))
	else
		lArm = A(lerpNum(0, -0.3, p), 0, 0) * A(0, 0, lerpNum(-side, -0.12, p))
	end
	local rLeg = A(lerpNum(0.1, -math.rad(14), p), 0, 0) * A(0, 0, lerpNum(0.12, 0.02, p))
	local lLeg = A(lerpNum(0.1, -math.rad(8), p), 0, 0) * A(0, 0, lerpNum(-0.12, -0.02, p))
	local knee = A(lerpNum(-0.15, -math.rad(25), p), 0, 0)
	local neck = A(math.rad(60) * p, 0, 0) -- head tilts up to look ahead

	setJoint("RightShoulder", rArm)
	setJoint("LeftShoulder", lArm)
	setJoint("RightHip", rLeg)
	setJoint("LeftHip", lLeg)
	setJoint("RightKnee", knee)
	setJoint("LeftKnee", knee)
	setJoint("Neck", neck)
end

local bodyGyro, bodyVelocity
local function toggleFly(on)
	state.flyEnabled = on
	local _, root, hum = getParts()

	if bodyGyro then bodyGyro:Destroy() bodyGyro = nil end
	if bodyVelocity then bodyVelocity:Destroy() bodyVelocity = nil end
	if not on then
		restorePose()
		if hum then hum.PlatformStand = false end
		return
	end
	if not root then return end
	if hum then hum.PlatformStand = true end

	local gyro = Instance.new("BodyGyro")
	gyro.P = 9e4
	gyro.MaxTorque = Vector3.new(9e4, 9e4, 9e4)
	gyro.CFrame = root.CFrame
	gyro.Parent = root
	local vel = Instance.new("BodyVelocity")
	vel.Velocity = Vector3.new(0, 0, 0)
	vel.MaxForce = Vector3.new(9e4, 9e4, 9e4)
	vel.Parent = root
	bodyGyro, bodyVelocity = gyro, vel

	local mine = session
	task.spawn(function()
		local curVel, blend = Vector3.new(), 0
		while running and session == mine and state.flyEnabled and root.Parent and bodyVelocity == vel do
			local camera = Workspace.CurrentCamera
			local camCF = camera.CFrame
			local dir = Vector3.new()
			if UserInputService:IsKeyDown(Enum.KeyCode.W) then dir = dir + camCF.LookVector end
			if UserInputService:IsKeyDown(Enum.KeyCode.S) then dir = dir - camCF.LookVector end
			if UserInputService:IsKeyDown(Enum.KeyCode.A) then dir = dir - camCF.RightVector end
			if UserInputService:IsKeyDown(Enum.KeyCode.D) then dir = dir + camCF.RightVector end
			if UserInputService:IsKeyDown(Enum.KeyCode.Space) then dir = dir + Vector3.new(0, 1, 0) end
			if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) then
				dir = dir - Vector3.new(0, 1, 0)
			end
			local target = dir.Magnitude > 0 and dir.Unit * state.flySpeed or Vector3.new(0, 0, 0)
			vel.Velocity = target

			local dt = RunService.RenderStepped:Wait()

			if state.flyPose then
				if not poseActive then capturePose() end
				curVel = curVel:Lerp(target, 1 - math.exp(-7 * dt))
				local flatLook = Vector3.new(camCF.LookVector.X, 0, camCF.LookVector.Z)
				flatLook = flatLook.Magnitude < 0.001 and Vector3.zAxis or flatLook.Unit

				local speedNow = curVel.Magnitude
				local pTarget, heading = 0, flatLook
				if speedNow > 2 then
					heading = curVel.Unit
					local facing = heading:Dot(camCF.LookVector) -- flying backwards stays upright
					pTarget = math.clamp(speedNow / (state.flySpeed * 0.75), 0, 1) * math.clamp((facing + 0.3) / 0.6, 0, 1)
				end
				blend = blend + (pTarget - blend) * (1 - math.exp(-6 * dt))

				local upright = CFrame.lookAt(Vector3.zero, flatLook)
				local hint = math.abs(heading.Y) > 0.98 and flatLook or Vector3.yAxis
				local horizontal = CFrame.lookAt(Vector3.zero, heading, hint) * CFrame.Angles(-math.pi / 2, 0, 0)
				gyro.CFrame = upright:Lerp(horizontal, blend)
				applyPose(blend)
			else
				if poseActive then restorePose() blend, curVel = 0, Vector3.new() end
				gyro.CFrame = camCF
			end
		end
		restorePose()
		if bodyVelocity == vel then
			if bodyGyro then bodyGyro:Destroy() bodyGyro = nil end
			vel:Destroy()
			bodyVelocity = nil
		end
	end)
end

---------------------------------------------------------------- Grab gun
local function grabGunAction()
	local _, root, hum = getParts()
	if not hum or hum.Health <= 0 or not root then return end
	if getMM2Role(lp) == "Murderer" then return end

	local drop
	for _, child in ipairs(Workspace:GetChildren()) do
		if child:FindFirstChild("GunDrop") then drop = child.GunDrop break end
	end
	drop = drop or Workspace:FindFirstChild("GunDrop")
	if drop then
		local back = root.CFrame
		root.CFrame = drop.CFrame
		task.wait(0.05)
		root.CFrame = back
	end
end

---------------------------------------------------------------- Fling
local savedFlingPos
local function flingStep()
	local _, root, hum = getParts()
	if state.flingEnabled and state.selectedTarget then
		local _, tRoot = targetRoot()
		if tRoot and root then
			savedFlingPos = savedFlingPos or root.CFrame
			if hum then hum.PlatformStand = true end
			root.CFrame = tRoot.CFrame
			root.Velocity = Vector3.new(30000, 30000, 30000)
			root.RotVelocity = Vector3.new(50000, 500
