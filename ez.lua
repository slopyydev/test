--!nocheck
repeat wait() until game:IsLoaded() and game.Players.LocalPlayer

-- Refactored Single-GUI AimHot (Client-Side, Post-Camera Render Binding + Unclamped ESP/Boxes, ScreenGui ESP/Box Fallback + Drawing Support, Never Auto-Disabled ESP, No FastFlags, Cached Visibility/Safe-Zone, Hardened No-Camlock Hook, Vertical Tabs, Scalable + Typeable Sliders, 3000m Limits)

local gameRef = game
local workspaceRef = workspace
local Players = gameRef:GetService("Players")
local RunService = gameRef:GetService("RunService")
local UserInputService = gameRef:GetService("UserInputService")
local CoreGui = gameRef:GetService("CoreGui")

local localPlayer = Players.LocalPlayer
local mouse = localPlayer:GetMouse()
local currentCamera = workspaceRef.CurrentCamera

local drawingLib = Drawing or drawing
local mouseMove = mousemoverel or (Input and Input.MouseMove)
local readFileFn = readfile
local writeFileFn = writefile
local checkCallerFn = checkcaller

if not (readFileFn and writeFileFn and gameRef.HttpGet) then
	warn("AH8: Exploit missing required APIs.")
	return
end

-- -------------------------------------------------------------------------
-- Single-Instance Guard & Connection Tracker
-- -------------------------------------------------------------------------
local uid = tostring(tick()) .. math.random(1, 100000) .. math.random(1, 100000)
if shared.ah8 and shared.ah8.close and shared.ah8.uid ~= uid then
	pcall(function()
		shared.ah8:close()
	end)
end

local connections = {}
local function trackConn(signal, fn)
	local conn = signal:Connect(fn)
	table.insert(connections, conn)
	return conn
end

trackConn(workspaceRef:GetPropertyChangedSignal("CurrentCamera"), function()
	currentCamera = workspaceRef.CurrentCamera
end)

-- -------------------------------------------------------------------------
-- Persistence (AimHot_v8_settings.txt)
-- -------------------------------------------------------------------------
local Settings = { fileName = "AimHot_v8_settings.txt", saved = {} }

local function encodeValue(val, depth)
	depth = depth or 0
	if depth > 8 then return "nil" end
	local t = typeof(val)
	if t == "boolean" then return "b:" .. (val and "1" or "0") end
	if t == "number" then return "n:" .. tostring(val) end
	if t == "string" then return "s:" .. string.format("%q", val) end
	if t == "Color3" then return string.format("c:%.4f,%.4f,%.4f", val.R, val.G, val.B) end
	return "nil"
end

local function decodeTable(raw)
	if type(raw) ~= "string" or raw == "" then return nil end
	local chunk = loadstring("return " .. raw)
	if not chunk then return nil end
	local ok, res = pcall(chunk)
	if ok and type(res) == "table" then
		local out = {}
		for k, v in pairs(res) do
			if type(v) == "string" then
				if v:sub(1, 2) == "b:" then
					out[k] = (v:sub(3) == "1")
				elseif v:sub(1, 2) == "n:" then
					out[k] = tonumber(v:sub(3))
				elseif v:sub(1, 2) == "s:" then
					local sFn = loadstring("return " .. v:sub(3))
					if sFn then
						local okS, sVal = pcall(sFn)
						if okS then out[k] = sVal end
					end
				elseif v:sub(1, 2) == "c:" then
					local r, g, b = v:sub(3):match("([^,]+),([^,]+),([^,]+)")
					if r and g and b then
						out[k] = Color3.new(tonumber(r) or 1, tonumber(g) or 1, tonumber(b) or 1)
					end
				end
			else
				out[k] = v
			end
		end
		return out
	end
	return nil
end

function Settings:Get(key, default)
	if self.saved[key] == nil and default ~= nil then self.saved[key] = default end
	local holder = { Value = self.saved[key] }
	function holder:Set(v)
		self.Value = v
		Settings.saved[key] = v
	end
	return holder
end

function Settings:Set(key, val)
	local prev = self.saved[key]
	self.saved[key] = val
	return prev
end

function Settings:Save()
	local parts = {}
	for k, v in pairs(self.saved) do
		table.insert(parts, string.format("[%q]=%q", k, encodeValue(v)))
	end
	pcall(writeFileFn, self.fileName, "return {" .. table.concat(parts, ",") .. "}")
end

function Settings:Load()
	local ok, raw = pcall(readFileFn, self.fileName)
	if ok and type(raw) == "string" then
		local decoded = decodeTable(raw)
		if decoded then
			for k, v in pairs(decoded) do self.saved[k] = v end
		end
	end
end

Settings:Load()

-- -------------------------------------------------------------------------
-- World / Ally / Safe-Zone / Visibility Cache
-- -------------------------------------------------------------------------
local World = {
	mychar = nil,
	myroot = nil,
	allyCache = {},
	rootCache = {},
	safeCache = {},
	visCache = {},
	safeZones = {},
	spawnPads = {},
}

local SAFE_NAME_PATTERNS = {
	"safezone",
	"safe_zone",
	"safe zone",
	"lobby",
	"spawnroom",
	"spawn_room",
	"sanctuary",
	"peace",
	"no_pvp",
	"nopvp",
}

local function matchesSafeName(name)
	if type(name) ~= "string" then return false end
	local lower = string.lower(name)
	for _, pat in ipairs(SAFE_NAME_PATTERNS) do
		if string.find(lower, pat, 1, true) then return true end
	end
	return false
end

local function refreshSafeZones()
	local zones, pads = {}, {}
	local function scanContainer(container)
		if not container then return end
		for _, inst in ipairs(container:GetDescendants()) do
			if inst:IsA("BasePart") and matchesSafeName(inst.Name) then
				table.insert(zones, inst)
			elseif inst:IsA("SpawnLocation") and inst.Enabled then
				table.insert(pads, inst)
			end
		end
	end
	scanContainer(workspaceRef:FindFirstChild("SafeZones") or workspaceRef:FindFirstChild("SafeZone"))
	scanContainer(workspaceRef:FindFirstChild("Map") or workspaceRef:FindFirstChild("Lobby"))
	for _, inst in ipairs(workspaceRef:GetChildren()) do
		if inst:IsA("BasePart") and matchesSafeName(inst.Name) then
			table.insert(zones, inst)
		elseif inst:IsA("SpawnLocation") and inst.Enabled then
			table.insert(pads, inst)
		end
	end
	World.safeZones = zones
	World.spawnPads = pads
end

local function pointInPartBounds(part, pos)
	if not part or not part.Parent then return false end
	local localPos = part.CFrame:PointToObjectSpace(pos)
	local half = part.Size * 0.5 + Vector3.new(2, 4, 2)
	return math.abs(localPos.X) <= half.X
		and math.abs(localPos.Y) <= half.Y
		and math.abs(localPos.Z) <= half.Z
end

local function computeIsInSafeZone(char, root, spawnRadius)
	if not char then return false end
	if char:FindFirstChildOfClass("ForceField") then return true end
	if char:GetAttribute("SafeZone") == true or char:GetAttribute("InSafeZone") == true or char:GetAttribute("Safe") == true then
		return true
	end
	local hum = char:FindFirstChildOfClass("Humanoid")
	if hum and (hum:GetAttribute("SafeZone") == true or hum:GetAttribute("InSafeZone") == true) then
		return true
	end

	local pos = (root and root.Position) or (char.PrimaryPart and char.PrimaryPart.Position)
	if not pos then return false end

	for _, zone in ipairs(World.safeZones) do
		if pointInPartBounds(zone, pos) then return true end
	end

	if spawnRadius and spawnRadius > 0 then
		for _, pad in ipairs(World.spawnPads) do
			if pad.Parent and pad.Enabled and (pad.Position - pos).Magnitude <= spawnRadius then
				return true
			end
		end
	end
	return false
end

local function computeIsAlly(player)
	if not player or player == localPlayer then return true end
	if localPlayer.Team ~= nil and player.Team == localPlayer.Team and player.Neutral == false then return true end
	if localPlayer.TeamColor and player.TeamColor == localPlayer.TeamColor and player.Neutral == false then return true end
	local char = player.Character
	if char and (char:GetAttribute("Ally") == true or char:GetAttribute("Friendly") == true) then return true end
	return false
end

local function refreshAllyCache()
	local nextCache = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		nextCache[plr] = computeIsAlly(plr)
	end
	World.allyCache = nextCache
end

function World.sameteam(player, referencePlayer)
	if referencePlayer and referencePlayer ~= localPlayer then
		if player == referencePlayer then return true end
		if referencePlayer.Team ~= nil and player.Team == referencePlayer.Team and referencePlayer.Neutral == false then return true end
		return false
	end
	local cached = World.allyCache[player]
	if cached ~= nil then return cached end
	local ally = computeIsAlly(player)
	World.allyCache[player] = ally
	return ally
end

function World.getcharacter(player)
	if not player then return nil end
	local char = player.Character
	if char and char:IsDescendantOf(gameRef) then return char end
	return workspaceRef:FindFirstChild(player.Name)
end

function World.getroot(target)
	if not target then return nil end
	if typeof(target) == "Instance" and target:IsA("Player") then target = World.getcharacter(target) end
	if not target then return nil end
	local cached = World.rootCache[target]
	if cached and cached.Parent == target then return cached end
	local root = target:FindFirstChild("HumanoidRootPart")
		or target:FindFirstChild("UpperTorso")
		or target:FindFirstChild("Torso")
		or target.PrimaryPart
	World.rootCache[target] = root
	return root
end

function World.getAimPart(char)
	if not char then return nil end
	return char:FindFirstChild("Head")
		or char:FindFirstChild("HumanoidRootPart")
		or char:FindFirstChild("UpperTorso")
		or char:FindFirstChild("Torso")
		or char.PrimaryPart
		or char:FindFirstChildWhichIsA("BasePart", true)
end

function World.getDistanceFromMe(pos)
	if not pos then return nil end
	if World.myroot and World.myroot:IsDescendantOf(gameRef) then
		return (World.myroot.Position - pos).Magnitude
	end
	if currentCamera then
		return (currentCamera.CFrame.Position - pos).Magnitude
	end
	return nil
end

function World.isalive(charOrPlayer, part)
	local char = charOrPlayer
	if typeof(charOrPlayer) == "Instance" and charOrPlayer:IsA("Player") then char = World.getcharacter(charOrPlayer) end
	if not char or not char:IsDescendantOf(gameRef) then return false end
	local root = part or World.getroot(char)
	if not root then return false end
	local hum = char:FindFirstChildOfClass("Humanoid")
	return hum and (hum.Health > 0) or (hum == nil)
end

function World.isvisible(model, part, maxObscuring)
	maxObscuring = maxObscuring or 0
	if not currentCamera or not part then return false, 0 end
	local origin = currentCamera.CFrame.Position
	local dir = part.Position - origin
	if dir.Magnitude <= 0 then return true, 0 end

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignoreList = { World.mychar, currentCamera }
	local tool = World.mychar and World.mychar:FindFirstChildOfClass("Tool")
	if tool then table.insert(ignoreList, tool) end
	params.FilterDescendantsInstances = ignoreList

	local count = 0
	local curOrigin = origin
	for _ = 1, maxObscuring + 1 do
		local res = workspaceRef:Raycast(curOrigin, part.Position - curOrigin, params)
		if not res then return true, count end
		if res.Instance:IsDescendantOf(model) then return true, count end
		if res.Instance.CanCollide ~= false then
			count += 1
			if count > maxObscuring then return false, count end
		end
		table.insert(params.FilterDescendantsInstances, res.Instance)
		curOrigin = res.Position + dir.Unit * 0.05
	end
	return false, count
end

function World.isvisibleCached(plr, model, part)
	local now = os.clock()
	local entry = World.visCache[plr]
	if entry and (now - entry.t) < 0.25 then
		return entry.v
	end
	local vis = World.isvisible(model, part, 0)
	World.visCache[plr] = { t = now, v = vis }
	return vis
end

local function updateSelfRoot(char)
	World.mychar = char
	World.myroot = char and World.getroot(char) or nil
end

updateSelfRoot(localPlayer.Character)
trackConn(localPlayer.CharacterAdded, function(char)
	task.wait(0.1)
	updateSelfRoot(char)
end)
trackConn(localPlayer.CharacterRemoving, function()
	updateSelfRoot(nil)
end)

local function hookPlayerTeam(plr)
	if plr == localPlayer then return end
	trackConn(plr:GetPropertyChangedSignal("Team"), function()
		World.allyCache[plr] = computeIsAlly(plr)
	end)
	trackConn(plr:GetPropertyChangedSignal("Neutral"), function()
		World.allyCache[plr] = computeIsAlly(plr)
	end)
end

trackConn(Players.PlayerAdded, function(plr)
	World.allyCache[plr] = computeIsAlly(plr)
	hookPlayerTeam(plr)
end)
trackConn(Players.PlayerRemoving, function(plr)
	World.allyCache[plr] = nil
	World.rootCache[plr] = nil
	World.safeCache[plr] = nil
	World.visCache[plr] = nil
end)
for _, plr in ipairs(Players:GetPlayers()) do
	hookPlayerTeam(plr)
end
refreshAllyCache()
refreshSafeZones()

-- -------------------------------------------------------------------------
-- Settings Bindings
-- -------------------------------------------------------------------------
local function bindSettings(backing)
	local proxy = {}
	setmetatable(proxy, {
		__index = function(_, k)
			local e = backing[k]
			return (type(e) == "table" and e.Value ~= nil) and e.Value or e
		end,
		__newindex = function(_, k, v)
			local e = backing[k]
			if type(e) == "table" and e.Set then e:Set(v) else backing[k] = v end
		end,
	})
	return proxy
end

local WHITE = Color3.fromRGB(255, 255, 255)
local DIM = Color3.fromRGB(145, 145, 145)
local VIS_WHITE = Color3.fromRGB(230, 230, 230)

local TRACER_COLORS = {
	White = Color3.fromRGB(255, 255, 255),
	Red = Color3.fromRGB(255, 65, 65),
	Green = Color3.fromRGB(65, 255, 130),
	Yellow = Color3.fromRGB(255, 230, 65),
	Black = Color3.fromRGB(12, 12, 12),
}
local TRACER_COLOR_ORDER = { "White", "Red", "Green", "Yellow", "Black" }

local Aimbot = bindSettings({
	ignoreteam = Settings:Get("aimbot.ignoreteam", true),
	ignoresafezone = Settings:Get("aimbot.ignoresafezone", true),
	safezoneradius = Settings:Get("aimbot.safezoneradius", 24),
	sensitivity = Settings:Get("aimbot.sensitivity", 0.5),
	locktotarget = Settings:Get("aimbot.locktotarget", true),
	checkifalive = Settings:Get("aimbot.checkifalive", true),
	ignorewalls = Settings:Get("aimbot.ignorewalls", true),
	maxobscuringparts = Settings:Get("aimbot.maxobscuringparts", 0),
	maxdistance = Settings:Get("aimbot.maxdistance", 3000),
	enabled = Settings:Get("aimbot.enabled", true),
	alwaysaim = Settings:Get("aimbot.alwaysaim", true),
	camlock = false,
	silentmode = Settings:Get("aimbot.silentmode", "Smart"),
	hookmouse = Settings:Get("aimbot.hookmouse", true),
	mousepull = Settings:Get("aimbot.mousepull", false),
	keybind = Settings:Get("aimbot.keybind", "MouseButton2"),
	presstoenable = Settings:Get("aimbot.presstoenable", false),
	aimscope = Settings:Get("aimbot.aimscope", "FOV"),
	fovsize = Settings:Get("aimbot.fovsize", 260),
	fovenabled = Settings:Get("aimbot.fovenabled", true),
	fovalways = Settings:Get("aimbot.fovalways", true),
	fovmode = Settings:Get("aimbot.fovmode", "Center"),
	fovsides = Settings:Get("aimbot.fovsides", 32),
	fovthickness = Settings:Get("aimbot.fovthickness", 1),
})

local Crosshair = bindSettings({
	enabled = Settings:Get("crosshair.enabled", false),
	size = Settings:Get("crosshair.size", 24),
	thickness = Settings:Get("crosshair.thickness", 1),
	color = WHITE,
	transparency = Settings:Get("crosshair.transparency", 0.15),
})

local Tracers = bindSettings({
	enabled = Settings:Get("tracers.enabled", true),
	fovonly = Settings:Get("tracers.fovonly", true),
	ignoresafezone = Settings:Get("tracers.ignoresafezone", true),
	colorname = Settings:Get("tracers.colorname", "White"),
	transparency = 0.65,
	thickness = 1.25,
	showteam = false,
	drawdistance = Settings:Get("tracers.drawdistance", 3000),
	showvisible = Settings:Get("tracers.showvisible", true),
})

local ESP = bindSettings({
	enabled = true,
	showteam = Settings:Get("esp.showteam", true),
	teamcolor = DIM,
	enemycolor = WHITE,
	visiblecolor = VIS_WHITE,
	size = Settings:Get("esp.size", 15),
	centertext = Settings:Get("esp.centertext", true),
	outline = Settings:Get("esp.outline", true),
	transparency = Settings:Get("esp.transparency", 0.1),
	drawdistance = math.huge,
	showvisible = Settings:Get("esp.showvisible", true),
	yoffset = Settings:Get("esp.yoffset", 0),
	offset = CFrame.new(),
	showhealth = Settings:Get("esp.showhealth", true),
	showdistance = true,
})

local Boxes = bindSettings({
	enabled = Settings:Get("boxes.enabled", true),
	transparency = Settings:Get("boxes.transparency", 0.2),
	thickness = Settings:Get("boxes.thickness", 1),
	showteam = Settings:Get("boxes.showteam", false),
	teamcolor = DIM,
	enemycolor = WHITE,
	visiblecolor = VIS_WHITE,
	thirddimension = Settings:Get("boxes.thirddimension", false),
	showvisible = Settings:Get("boxes.showvisible", true),
	dist3d = Settings:Get("boxes.dist3d", 1000),
	drawdistance = math.huge,
	color = WHITE,
})

local _Visuals = { enabled = true }
local uiScaleVal = math.clamp(tonumber(Settings:Get("hud.scale", 1).Value) or 1, 0.65, 1.65)

local function refreshSafeCache()
	local nextSafe = {}
	local rad = Aimbot.safezoneradius or 0
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr == localPlayer then continue end
		local char = World.getcharacter(plr)
		local root = char and World.getroot(char)
		nextSafe[plr] = computeIsInSafeZone(char, root, rad)
	end
	World.safeCache = nextSafe
end

function World.isSafe(player, char, root)
	if not player then return false end
	local cached = World.safeCache[player]
	if cached ~= nil then return cached end
	local safe = computeIsInSafeZone(char or World.getcharacter(player), root or World.getroot(char), Aimbot.safezoneradius or 0)
	World.safeCache[player] = safe
	return safe
end

local function isCharUnhittable(char, root)
	if not char or not char:IsDescendantOf(gameRef) then return true end
	if not root or not root:IsDescendantOf(gameRef) then return true end
	if char:FindFirstChildOfClass("ForceField") then return true end

	local hum = char:FindFirstChildOfClass("Humanoid")
	if hum and hum.Health <= 0 then return true end

	if char:GetAttribute("Invulnerable") == true or char:GetAttribute("GodMode") == true or char:GetAttribute("Protected") == true then
		return true
	end
	if hum and (hum:GetAttribute("Invulnerable") == true or hum:GetAttribute("GodMode") == true) then
		return true
	end

	local ffFlag = char:FindFirstChild("ForceFieldActive") or char:FindFirstChild("SpawnProtection") or char:FindFirstChild("SafeZone")
	if ffFlag and ffFlag:IsA("BoolValue") and ffFlag.Value == true then
		return true
	end
	return false
end

function World.isUnhittable(plr, char, root)
	char = char or World.getcharacter(plr)
	root = root or (char and World.getroot(char))
	if isCharUnhittable(char, root) then return true end
	if Aimbot.ignoresafezone and World.isSafe(plr, char, root) then return true end
	return false
end

refreshSafeCache()

-- -------------------------------------------------------------------------
-- Distance & FOV Helpers
-- -------------------------------------------------------------------------
local function withinMaxDistance(dist, maxDist)
	if not maxDist or maxDist <= 0 then return true end
	if not dist then return true end
	return dist <= maxDist
end

local function getFovAnchor(vp)
	if Aimbot.fovmode == "Mouse" then return Vector2.new(mouse.X, mouse.Y + 36) end
	return Vector2.new(vp.X * 0.5, vp.Y * 0.5)
end

local function isInFov(worldPos, anchor, radius)
	local screenPos, onScreen = currentCamera:WorldToViewportPoint(worldPos)
	if not onScreen or screenPos.Z <= 0 then return false, screenPos, math.huge end
	local dist = (anchor - Vector2.new(screenPos.X, screenPos.Y)).Magnitude
	return dist <= radius, screenPos, dist
end

local function passesAimScope(part, screenPos, onScreen, anchor, radius)
	local scope = Aimbot.aimscope
	if scope == "360" then return true end
	if scope == "180" then
		local camCF = currentCamera.CFrame
		return camCF.LookVector:Dot((part.Position - camCF.Position).Unit) >= 0
	end
	if not onScreen or screenPos.Z <= 0 then return false end
	return (anchor - Vector2.new(screenPos.X, screenPos.Y)).Magnitude <= radius
end

-- -------------------------------------------------------------------------
-- Target State + Hardened No-Camlock Hook Layer
-- -------------------------------------------------------------------------
local aimHeld, aimToggled, aimStopped = false, false, false
local activeTarget = { part = nil, player = nil, pos = nil }
local hookHits = 0
local inHookDispatch = false

local function clearActiveTarget()
	activeTarget.part = nil
	activeTarget.player = nil
	activeTarget.pos = nil
	if shared.ah8 then
		shared.ah8.targetPart = nil
		shared.ah8.targetPos = nil
	end
end

local function isAimEngaged()
	if not Aimbot.enabled or aimStopped then return false end
	if Aimbot.alwaysaim then return true end
	return Aimbot.presstoenable and aimHeld or aimToggled
end

local function isTargetValid(plr, char, part, anchor, radius)
	if not plr or plr == localPlayer then return false end
	if Aimbot.ignoreteam and World.sameteam(plr) then return false end
	if not char or not char:IsDescendantOf(gameRef) then return false end
	if not part or not part:IsDescendantOf(gameRef) then return false end
	if Aimbot.checkifalive and not World.isalive(char, part) then return false end

	local root = World.getroot(char)
	if World.isUnhittable(plr, char, root) then return false end

	local dist = World.getDistanceFromMe(part.Position)
	if not withinMaxDistance(dist, Aimbot.maxdistance) then return false end

	local screenPos, onScreen = currentCamera:WorldToViewportPoint(part.Position)
	if not passesAimScope(part, screenPos, onScreen, anchor, radius) then return false end

	if Aimbot.ignorewalls == false and not World.isvisible(char, part, Aimbot.maxobscuringparts or 0) then
		return false
	end
	return true
end

local function getClosestTarget(anchor, radius)
	local bestScore = math.huge
	local bestPart, bestPlayer
	local camCF = currentCamera.CFrame

	for _, plr in ipairs(Players:GetPlayers()) do
		if plr == localPlayer then continue end
		local char = World.getcharacter(plr)
		local part = char and World.getAimPart(char)
		if not isTargetValid(plr, char, part, anchor, radius) then continue end

		local screenPos, onScreen = currentCamera:WorldToViewportPoint(part.Position)
		local score
		if Aimbot.aimscope == "FOV" and onScreen and screenPos.Z > 0 then
			score = (anchor - Vector2.new(screenPos.X, screenPos.Y)).Magnitude
		else
			local dir = (part.Position - camCF.Position).Unit
			local anglePenalty = (1 - math.clamp(camCF.LookVector:Dot(dir), -1, 1)) * 500
			score = (part.Position - camCF.Position).Magnitude + anglePenalty
		end

		if score < bestScore then
			bestScore = score
			bestPart = part
			bestPlayer = plr
		end
	end

	return bestPart, bestPlayer
end

local function canHookRedirect()
	if aimStopped or not Aimbot.enabled or not isAimEngaged() then return false end
	if Aimbot.silentmode == "Off" then return false end
	if not activeTarget.pos or not activeTarget.part or not activeTarget.part:IsDescendantOf(gameRef) then return false end
	if activeTarget.player and World.isUnhittable(activeTarget.player) then return false end
	return true
end

local function isExternalCaller()
	if type(checkCallerFn) ~= "function" then return true end
	local ok, res = pcall(checkCallerFn)
	return ok and res or false
end

local hookInstalled = false
local origNamecall, origIndex

if type(hookmetamethod) == "function" and type(getnamecallmethod) == "function" then
	pcall(function()
		origNamecall = hookmetamethod(gameRef, "__namecall", function(self, ...)
			local method = getnamecallmethod()
			if not inHookDispatch and isExternalCaller() and canHookRedirect() and self == workspaceRef then
				local targetPos = activeTarget.pos
				local args = { ... }

				if method == "Raycast" and typeof(args[1]) == "Vector3" then
					local origin = args[1]
					local dir = args[2]
					local mag = (typeof(dir) == "Vector3" and dir.Magnitude > 1) and dir.Magnitude or 1000
					args[2] = (targetPos - origin).Unit * mag
					hookHits += 1
					inHookDispatch = true
					local ok, ret = pcall(origNamecall, self, unpack(args))
					inHookDispatch = false
					if ok then return ret end
				elseif (method == "FindPartOnRay" or method == "FindPartOnRayWithIgnoreList" or method == "FindPartOnRayWithWhitelist")
					and typeof(args[1]) == "Ray" then
					local ray = args[1]
					local mag = math.max(ray.Direction.Magnitude, 1000)
					args[1] = Ray.new(ray.Origin, (targetPos - ray.Origin).Unit * mag)
					hookHits += 1
					inHookDispatch = true
					local ok, ret = pcall(origNamecall, self, unpack(args))
					inHookDispatch = false
					if ok then return ret end
				end
			end
			return origNamecall(self, ...)
		end)
		hookInstalled = true
	end)

	pcall(function()
		origIndex = hookmetamethod(gameRef, "__index", function(self, key)
			if not inHookDispatch and isExternalCaller() and Aimbot.hookmouse and Aimbot.silentmode == "Strict" and canHookRedirect() and self == mouse then
				local targetPos = activeTarget.pos
				if key == "Hit" then
					hookHits += 1
					return CFrame.new(targetPos)
				elseif key == "UnitRay" then
					local origin = currentCamera.CFrame.Position
					hookHits += 1
					return Ray.new(origin, (targetPos - origin).Unit)
				elseif key == "Origin" then
					return currentCamera.CFrame.Position
				end
			end
			return origIndex(self, key)
		end)
	end)
end

trackConn(UserInputService.InputBegan, function(input)
	if not Aimbot.enabled or Aimbot.alwaysaim then return end
	local code = (input.KeyCode ~= Enum.KeyCode.Unknown) and input.KeyCode or input.UserInputType
	if code.Name ~= Aimbot.keybind then return end
	if Aimbot.presstoenable then aimHeld = true else aimToggled = not aimToggled end
end)

trackConn(UserInputService.InputEnded, function(input)
	local code = (input.KeyCode ~= Enum.KeyCode.Unknown) and input.KeyCode or input.UserInputType
	if code.Name == Aimbot.keybind and Aimbot.presstoenable then aimHeld = false end
end)

local function stepAimbot()
	if not isAimEngaged() or not World.mychar or not World.mychar:IsDescendantOf(gameRef) then
		clearActiveTarget()
		return
	end

	local anchor = getFovAnchor(currentCamera.ViewportSize)
	local keepLock = false

	if Aimbot.locktotarget and activeTarget.player and activeTarget.part then
		local char = World.getcharacter(activeTarget.player)
		keepLock = isTargetValid(activeTarget.player, char, activeTarget.part, anchor, Aimbot.fovsize)
	end

	if not keepLock then
		local part, plr = getClosestTarget(anchor, Aimbot.fovsize)
		activeTarget.part = part
		activeTarget.player = plr
	end

	activeTarget.pos = activeTarget.part and activeTarget.part.Position or nil
	if shared.ah8 then
		shared.ah8.targetPart = activeTarget.part
		shared.ah8.targetPos = activeTarget.pos
	end

	if activeTarget.part and Aimbot.mousepull and mouseMove then
		local screenPos, onScreen = currentCamera:WorldToViewportPoint(activeTarget.part.Position)
		if onScreen and screenPos.Z > 0 then
			mouseMove((screenPos.X - mouse.X) * Aimbot.sensitivity, (screenPos.Y - mouse.Y) * Aimbot.sensitivity)
		end
	end
end

-- -------------------------------------------------------------------------
-- Reworked Client-Side ESP (ScreenGui Labels/Boxes + Drawing Tracers/FOV)
-- -------------------------------------------------------------------------
local espGui = Instance.new("ScreenGui")
espGui.Name = "AH8_ESPFallback"
espGui.ResetOnSpawn = false
espGui.IgnoreGuiInset = true
espGui.DisplayOrder = 999999
espGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
pcall(function()
	espGui.Parent = CoreGui
end)
if not espGui.Parent then espGui.Parent = localPlayer:WaitForChild("PlayerGui") end

local guiEspMap = {}
local guiBoxMap = {}

local function getOrMakeEspLabel(plr)
	local lbl = guiEspMap[plr]
	if lbl and lbl.Parent then return lbl end
	lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.Font = Enum.Font.GothamBold
	lbl.TextStrokeTransparency = 0.2
	lbl.TextStrokeColor3 = Color3.new(0, 0, 0)
	lbl.Size = UDim2.fromOffset(280, 20)
	lbl.AnchorPoint = Vector2.new(0.5, 0.5)
	lbl.Visible = false
	lbl.Parent = espGui
	guiEspMap[plr] = lbl
	return lbl
end

local function getOrMakeBoxFrame(plr)
	local box = guiBoxMap[plr]
	if box and box.Parent then return box end
	box = Instance.new("Frame")
	box.BackgroundTransparency = 1
	box.BorderSizePixel = 0
	box.Visible = false
	local stroke = Instance.new("UIStroke")
	stroke.Name = "BoxStroke"
	stroke.Thickness = 1
	stroke.Transparency = 0.2
	stroke.Parent = box
	box.Parent = espGui
	guiBoxMap[plr] = box
	return box
end

local function makeDrawing(kind, props)
	if not drawingLib or type(drawingLib.new) ~= "function" then return nil end
	local ok, obj = pcall(drawingLib.new, kind)
	if not ok or not obj then return nil end
	for k, v in pairs(props) do
		pcall(function()
			obj[k] = v
		end)
	end
	return obj
end

local chH, chV, fovCircle, watermarkText
local tracerMap = {}
local visualFrameStamp = 0

local function hidePlayerVisuals(plr)
	if guiEspMap[plr] then guiEspMap[plr].Visible = false end
	if guiBoxMap[plr] then guiBoxMap[plr].Visible = false end
	if tracerMap[plr] then
		pcall(function()
			tracerMap[plr].Visible = false
		end)
	end
end

local function removePlayerVisuals(plr)
	if tracerMap[plr] then
		pcall(function()
			tracerMap[plr]:Remove()
		end)
		tracerMap[plr] = nil
	end
	if guiEspMap[plr] then
		pcall(function()
			guiEspMap[plr]:Destroy()
		end)
		guiEspMap[plr] = nil
	end
	if guiBoxMap[plr] then
		pcall(function()
			guiBoxMap[plr]:Destroy()
		end)
		guiBoxMap[plr] = nil
	end
	World.rootCache[plr] = nil
	World.safeCache[plr] = nil
	World.visCache[plr] = nil
end

trackConn(Players.PlayerRemoving, removePlayerVisuals)

local function hookPlayerChar(plr)
	if plr == localPlayer then return end
	trackConn(plr.CharacterRemoving, function()
		hidePlayerVisuals(plr)
		World.rootCache[plr] = nil
	end)
end

trackConn(Players.PlayerAdded, function(plr)
	World.allyCache[plr] = computeIsAlly(plr)
	hookPlayerTeam(plr)
	hookPlayerChar(plr)
end)
for _, plr in ipairs(Players:GetPlayers()) do
	hookPlayerChar(plr)
end

local function resolveColor(cfg, plr, char, part, isAlly)
	if isAlly then return cfg.teamcolor or DIM end
	if cfg.showvisible and World.isvisibleCached(plr, char, part) then return cfg.visiblecolor or WHITE end
	return cfg.enemycolor or WHITE
end

local function getTracerOrigin(vp)
	if World.myroot and World.myroot:IsDescendantOf(gameRef) then
		local pos, onScreen = currentCamera:WorldToViewportPoint(World.myroot.Position)
		if onScreen and pos.Z > 0 then return Vector2.new(pos.X, pos.Y) end
	end
	return Vector2.new(vp.X * 0.5, vp.Y)
end

local function getSimpleBounds(root)
	return root.CFrame, Vector3.new(4, 6.2, 2)
end

local function stepVisuals()
	currentCamera = workspaceRef.CurrentCamera
	if not currentCamera then return end

	visualFrameStamp += 1
	local stamp = visualFrameStamp
	local seenPlayers = {}

	local vp = currentCamera.ViewportSize
	local cx, cy = vp.X * 0.5, vp.Y * 0.5
	local fovAnchor = getFovAnchor(vp)
	local engaged = isAimEngaged()

	if not watermarkText then
		watermarkText = makeDrawing("Text", {
			Text = "AIMHOT // MONO", Color = WHITE, Size = 15, Transparency = 0.85, Outline = true, Visible = true,
		})
	end
	if watermarkText then
		pcall(function()
			watermarkText.Position = Vector2.new(cx, 8)
			watermarkText.Center = true
			watermarkText.Visible = true
		end)
	end

	local shouldShowFov = Aimbot.fovenabled and (Aimbot.fovalways or engaged)
	if shouldShowFov then
		if not fovCircle then
			fovCircle = makeDrawing("Circle", { Filled = false, Transparency = 0.9, Color = WHITE })
		end
		if fovCircle then
			pcall(function()
				fovCircle.Visible = true
				fovCircle.Position = fovAnchor
				fovCircle.Radius = Aimbot.fovsize
				fovCircle.NumSides = Aimbot.fovsides
				fovCircle.Thickness = Aimbot.fovthickness
			end)
		end
	elseif fovCircle then
		pcall(function()
			fovCircle:Remove()
		end)
		fovCircle = nil
	end

	if Crosshair.enabled then
		if not chH then
			chH = makeDrawing("Line", { Visible = true })
			chV = makeDrawing("Line", { Visible = true })
		end
		if chH and chV then
			local half = Crosshair.size * 0.5
			local alpha = math.clamp(1 - Crosshair.transparency, 0, 1)
			pcall(function()
				chH.Visible = true
				chV.Visible = true
				chH.Color = WHITE
				chV.Color = WHITE
				chH.Thickness = Crosshair.thickness
				chV.Thickness = Crosshair.thickness
				chH.Transparency = alpha
				chV.Transparency = alpha
				chH.From = Vector2.new(cx - half, cy)
				chH.To = Vector2.new(cx + half, cy)
				chV.From = Vector2.new(cx, cy - half)
				chV.To = Vector2.new(cx, cy + half)
			end)
		end
	elseif chH then
		pcall(function()
			chH:Remove()
			chV:Remove()
		end)
		chH = nil
		chV = nil
	end

	local origin = getTracerOrigin(vp)
	local tracerColor = TRACER_COLORS[Tracers.colorname] or WHITE
	ESP.offset = CFrame.new(0, ESP.yoffset, 0)

	for _, plr in ipairs(Players:GetPlayers()) do
		if plr == localPlayer then continue end
		seenPlayers[plr] = stamp

		local char = World.getcharacter(plr)
		local root = char and World.getroot(char)
		if not char or not root or not char:IsDescendantOf(gameRef) then
			hidePlayerVisuals(plr)
			continue
		end

		local isAlly = World.sameteam(plr)
		local inSafe = World.isSafe(plr, char, root)
		local unhittable = World.isUnhittable(plr, char, root) or (Tracers.ignoresafezone and inSafe)
		local hum = char:FindFirstChildOfClass("Humanoid")
		local inFov, screenPos, _ = isInFov(root.Position, fovAnchor, Aimbot.fovsize)
		local onScreen = screenPos.Z > 0
		local dist = World.getDistanceFromMe(root.Position)
		local color = resolveColor(ESP, plr, char, root, isAlly)

		local tracerOk = Tracers.enabled
			and not isAlly
			and not unhittable
			and onScreen
			and (not Tracers.fovonly or inFov)
			and withinMaxDistance(dist, Tracers.drawdistance)

		if tracerOk then
			local line = tracerMap[plr] or makeDrawing("Line", { Visible = false })
			tracerMap[plr] = line
			if line then
				pcall(function()
					line.Visible = true
					line.From = origin
					line.To = Vector2.new(screenPos.X, screenPos.Y)
					line.Thickness = Tracers.thickness
					line.Transparency = math.clamp(1 - Tracers.transparency, 0, 1)
					line.Color = tracerColor
				end)
			end
		elseif tracerMap[plr] then
			pcall(function()
				tracerMap[plr].Visible = false
			end)
		end

		local boundsCF, boundsSize = getSimpleBounds(root)
		local halfY = boundsSize.Y * 0.5
		local topWorld = (boundsCF * CFrame.new(0, halfY + 0.4, 0) * ESP.offset).Position
		local botWorld = (boundsCF * CFrame.new(0, -halfY, 0)).Position
		local topPos, topVis = currentCamera:WorldToViewportPoint(topWorld)
		local botPos, botVis = currentCamera:WorldToViewportPoint(botWorld)
		local validDepth = (topPos.Z > 0) and (botPos.Z > 0)

		if ESP.enabled and (ESP.showteam or not isAlly) and (topVis or onScreen) and (topPos.Z > 0 or screenPos.Z > 0) then
			local lbl = getOrMakeEspLabel(plr)
			local x = (topPos.Z > 0) and topPos.X or screenPos.X
			local y = (topPos.Z > 0) and topPos.Y or screenPos.Y
			lbl.Visible = true
			lbl.Position = UDim2.fromOffset(x, y)
			lbl.TextColor3 = color
			lbl.TextSize = math.clamp(ESP.size, 10, 24)
			lbl.TextTransparency = math.clamp(ESP.transparency, 0, 0.9)
			local parts = { plr.Name }
			if inSafe then table.insert(parts, "SAFE") end
			if hum and ESP.showhealth then
				table.insert(parts, string.format("%d/%d", math.floor(hum.Health + 0.5), math.floor(hum.MaxHealth + 0.5)))
			end
			if dist and ESP.showdistance then
				table.insert(parts, tostring(math.floor(dist + 0.5)) .. "m")
			end
			lbl.Text = "[" .. table.concat(parts, " | ") .. "]"
		elseif guiEspMap[plr] then
			guiEspMap[plr].Visible = false
		end

		if Boxes.enabled and (Boxes.showteam or not isAlly) and (topVis or botVis or onScreen) and validDepth then
			local box = getOrMakeBoxFrame(plr)
			local boxHeight = math.max(math.abs(botPos.Y - topPos.Y), 14)
			local boxWidth = math.max(boxHeight * 0.58, 10)
			local centerX = (topPos.X + botPos.X) * 0.5
			local topY = math.min(topPos.Y, botPos.Y)
			box.Visible = true
			box.Position = UDim2.fromOffset(centerX - boxWidth * 0.5, topY)
			box.Size = UDim2.fromOffset(boxWidth, boxHeight)
			local stroke = box:FindFirstChild("BoxStroke")
			if stroke and stroke:IsA("UIStroke") then
				stroke.Color = color
				stroke.Thickness = math.clamp(Boxes.thickness, 1, 4)
				stroke.Transparency = math.clamp(Boxes.transparency, 0, 0.9)
			end
		elseif guiBoxMap[plr] then
			guiBoxMap[plr].Visible = false
		end
	end

	for plr in pairs(guiEspMap) do
		if seenPlayers[plr] ~= stamp then
			hidePlayerVisuals(plr)
		end
	end
end

-- -------------------------------------------------------------------------
-- Single Minimal Monochrome ScreenGui (Vertical Tabs + Scalable + Typeable)
-- -------------------------------------------------------------------------
local guiKeybind = Settings:Get("hud.keybind", "RightAlt").Value
local listeningKeybind = false

local screenGui = Instance.new("ScreenGui")
screenGui.Name = "AimHotMonoGUI"
screenGui.ResetOnSpawn = false
screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

local okParent = pcall(function()
	screenGui.Parent = CoreGui
end)
if not okParent then screenGui.Parent = localPlayer:WaitForChild("PlayerGui") end

local mainFrame = Instance.new("Frame")
mainFrame.Size = UDim2.fromOffset(540, 350)
mainFrame.Position = UDim2.fromScale(0.5, 0.5) - UDim2.fromOffset(270, 175)
mainFrame.BackgroundColor3 = Color3.fromRGB(10, 10, 10)
mainFrame.BorderSizePixel = 0
mainFrame.Parent = screenGui
Instance.new("UICorner", mainFrame).CornerRadius = UDim.new(0, 6)
local stroke = Instance.new("UIStroke", mainFrame)
stroke.Color = Color3.fromRGB(48, 48, 48)
stroke.Thickness = 1

local uiScale = Instance.new("UIScale")
uiScale.Scale = uiScaleVal
uiScale.Parent = mainFrame

do
	local dragging, dragStart, startPos
	mainFrame.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			dragStart = input.Position
			startPos = mainFrame.Position
		end
	end)
	trackConn(UserInputService.InputChanged, function(input)
		if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
			local d = (input.Position - dragStart) / math.max(uiScale.Scale, 0.01)
			mainFrame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end)
	trackConn(UserInputService.InputEnded, function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
	end)
end

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 34)
header.BackgroundColor3 = Color3.fromRGB(16, 16, 16)
header.BorderSizePixel = 0
header.Parent = mainFrame
Instance.new("UICorner", header).CornerRadius = UDim.new(0, 6)

local title = Instance.new("TextLabel")
title.Size = UDim2.new(1, -138, 1, 0)
title.Position = UDim2.fromOffset(12, 0)
title.BackgroundTransparency = 1
title.Text = "AIMHOT // MONO"
title.TextColor3 = WHITE
title.Font = Enum.Font.GothamBold
title.TextSize = 12
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = header

local statusBadge = Instance.new("TextLabel")
statusBadge.Size = UDim2.fromOffset(120, 20)
statusBadge.Position = UDim2.new(1, -130, 0.5, -10)
statusBadge.BackgroundColor3 = Color3.fromRGB(26, 26, 26)
statusBadge.TextColor3 = WHITE
statusBadge.Font = Enum.Font.GothamMedium
statusBadge.TextSize = 10
statusBadge.Text = string.format("HK:%s (0)", hookInstalled and "ON" or "OFF")
statusBadge.Parent = header
Instance.new("UICorner", statusBadge).CornerRadius = UDim.new(0, 4)

local tabBar = Instance.new("Frame")
tabBar.Size = UDim2.new(0, 128, 1, -50)
tabBar.Position = UDim2.fromOffset(8, 42)
tabBar.BackgroundColor3 = Color3.fromRGB(14, 14, 14)
tabBar.BorderSizePixel = 0
tabBar.Parent = mainFrame
Instance.new("UICorner", tabBar).CornerRadius = UDim.new(0, 5)
local tabPad = Instance.new("UIPadding", tabBar)
tabPad.PaddingTop = UDim.new(0, 6)
tabPad.PaddingBottom = UDim.new(0, 6)
tabPad.PaddingLeft = UDim.new(0, 6)
tabPad.PaddingRight = UDim.new(0, 6)
local tabLayout = Instance.new("UIListLayout", tabBar)
tabLayout.FillDirection = Enum.FillDirection.Vertical
tabLayout.Padding = UDim.new(0, 5)

local body = Instance.new("Frame")
body.Size = UDim2.new(1, -152, 1, -50)
body.Position = UDim2.fromOffset(144, 42)
body.BackgroundTransparency = 1
body.Parent = mainFrame

local pages, tabButtons = {}, {}

local function createPage(name)
	local page = Instance.new("ScrollingFrame")
	page.Size = UDim2.fromScale(1, 1)
	page.BackgroundTransparency = 1
	page.ScrollBarThickness = 3
	page.ScrollBarImageColor3 = WHITE
	page.CanvasSize = UDim2.new(0, 0, 0, 0)
	page.AutomaticCanvasSize = Enum.AutomaticSize.Y
	page.Visible = false
	page.Parent = body
	local layout = Instance.new("UIListLayout", page)
	layout.Padding = UDim.new(0, 5)
	pages[name] = page

	local btn = Instance.new("TextButton")
	btn.Size = UDim2.new(1, 0, 0, 30)
	btn.BackgroundColor3 = Color3.fromRGB(22, 22, 22)
	btn.TextColor3 = DIM
	btn.Font = Enum.Font.GothamMedium
	btn.TextSize = 11
	btn.Text = name
	btn.Parent = tabBar
	Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 5)
	tabButtons[name] = btn

	btn.MouseButton1Click:Connect(function()
		for k, p in pairs(pages) do
			local active = (k == name)
			p.Visible = active
			tabButtons[k].BackgroundColor3 = active and WHITE or Color3.fromRGB(22, 22, 22)
			tabButtons[k].TextColor3 = active and Color3.fromRGB(10, 10, 10) or DIM
		end
	end)
	return page
end

local function addToggle(page, label, initial, onChange)
	local row = Instance.new("TextButton")
	row.Size = UDim2.new(1, -6, 0, 30)
	row.BackgroundColor3 = Color3.fromRGB(18, 18, 18)
	row.Text = ""
	row.Parent = page
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -64, 1, 0)
	lbl.Position = UDim2.fromOffset(10, 0)
	lbl.BackgroundTransparency = 1
	lbl.Text = label
	lbl.TextColor3 = WHITE
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 11
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Parent = row

	local state = initial
	local pill = Instance.new("Frame")
	pill.Size = UDim2.fromOffset(40, 18)
	pill.Position = UDim2.new(1, -48, 0.5, -9)
	pill.BackgroundColor3 = state and WHITE or Color3.fromRGB(48, 48, 48)
	pill.Parent = row
	Instance.new("UICorner", pill).CornerRadius = UDim.new(1, 0)

	row.MouseButton1Click:Connect(function()
		state = not state
		pill.BackgroundColor3 = state and WHITE or Color3.fromRGB(48, 48, 48)
		onChange(state)
	end)
end

local function addCycle(page, label, options, initial, onChange)
	local idx = 1
	for i, opt in ipairs(options) do
		if opt == initial then
			idx = i
			break
		end
	end

	local row = Instance.new("TextButton")
	row.Size = UDim2.new(1, -6, 0, 30)
	row.BackgroundColor3 = Color3.fromRGB(18, 18, 18)
	row.Text = ""
	row.Parent = page
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(0.55, 0, 1, 0)
	lbl.Position = UDim2.fromOffset(10, 0)
	lbl.BackgroundTransparency = 1
	lbl.Text = label
	lbl.TextColor3 = WHITE
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 11
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Parent = row

	local valLbl = Instance.new("TextLabel")
	valLbl.Size = UDim2.new(0.42, -10, 1, 0)
	valLbl.Position = UDim2.new(0.58, 0, 0, 0)
	valLbl.BackgroundTransparency = 1
	valLbl.Text = tostring(options[idx])
	valLbl.TextColor3 = WHITE
	valLbl.Font = Enum.Font.GothamBold
	valLbl.TextSize = 11
	valLbl.TextXAlignment = Enum.TextXAlignment.Right
	valLbl.Parent = row

	row.MouseButton1Click:Connect(function()
		idx = (idx % #options) + 1
		valLbl.Text = tostring(options[idx])
		onChange(options[idx])
	end)
end

local function addKeybind(page, label, currentKeyName, onChange)
	local row = Instance.new("TextButton")
	row.Size = UDim2.new(1, -6, 0, 30)
	row.BackgroundColor3 = Color3.fromRGB(18, 18, 18)
	row.Text = ""
	row.Parent = page
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(0.55, 0, 1, 0)
	lbl.Position = UDim2.fromOffset(10, 0)
	lbl.BackgroundTransparency = 1
	lbl.Text = label
	lbl.TextColor3 = WHITE
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 11
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Parent = row

	local keyLbl = Instance.new("TextLabel")
	keyLbl.Size = UDim2.new(0.42, -10, 1, 0)
	keyLbl.Position = UDim2.new(0.58, 0, 0, 0)
	keyLbl.BackgroundTransparency = 1
	keyLbl.Text = tostring(currentKeyName)
	keyLbl.TextColor3 = WHITE
	keyLbl.Font = Enum.Font.GothamBold
	keyLbl.TextSize = 11
	keyLbl.TextXAlignment = Enum.TextXAlignment.Right
	keyLbl.Parent = row

	local captureConn
	row.MouseButton1Click:Connect(function()
		if listeningKeybind then return end
		listeningKeybind = true
		keyLbl.Text = "[PRESS KEY]"

		captureConn = UserInputService.InputBegan:Connect(function(input, processed)
			if processed then return end
			local chosen
			if input.KeyCode ~= Enum.KeyCode.Unknown then
				chosen = input.KeyCode.Name
			elseif input.UserInputType == Enum.UserInputType.MouseButton3 then
				chosen = "MouseButton3"
			end
			if not chosen then return end

			guiKeybind = chosen
			keyLbl.Text = chosen
			listeningKeybind = false
			if captureConn then
				captureConn:Disconnect()
				captureConn = nil
			end
			onChange(chosen)
		end)
	end)
end

local function addSlider(page, label, minVal, maxVal, initial, suffix, zeroLabel, decimals, onChange)
	decimals = decimals or 0
	local currentVal = initial

	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, -6, 0, 44)
	row.BackgroundColor3 = Color3.fromRGB(18, 18, 18)
	row.Parent = page
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(1, -96, 0, 18)
	lbl.Position = UDim2.fromOffset(10, 3)
	lbl.BackgroundTransparency = 1
	lbl.Text = label
	lbl.TextColor3 = WHITE
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 11
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Parent = row

	local inputBox = Instance.new("TextBox")
	inputBox.Size = UDim2.fromOffset(78, 18)
	inputBox.Position = UDim2.new(1, -86, 0, 3)
	inputBox.BackgroundColor3 = Color3.fromRGB(28, 28, 28)
	inputBox.TextColor3 = WHITE
	inputBox.Font = Enum.Font.GothamBold
	inputBox.TextSize = 10
	inputBox.ClearTextOnFocus = true
	inputBox.Parent = row
	Instance.new("UICorner", inputBox).CornerRadius = UDim.new(0, 4)

	local bar = Instance.new("TextButton")
	bar.Size = UDim2.new(1, -20, 0, 6)
	bar.Position = UDim2.fromOffset(10, 30)
	bar.BackgroundColor3 = Color3.fromRGB(45, 45, 45)
	bar.Text = ""
	bar.Parent = row
	Instance.new("UICorner", bar).CornerRadius = UDim.new(1, 0)

	local fill = Instance.new("Frame")
	fill.BackgroundColor3 = WHITE
	fill.BorderSizePixel = 0
	fill.Parent = bar
	Instance.new("UICorner", fill).CornerRadius = UDim.new(1, 0)

	local function fmtText(v)
		if zeroLabel and v <= 0 then return zeroLabel end
		if decimals <= 0 then return string.format("%d%s", math.floor(v + 0.5), suffix or "") end
		return string.format("%." .. tostring(decimals) .. "f%s", v, suffix or "")
	end

	local function applyValue(v, syncBox)
		v = math.clamp(tonumber(v) or currentVal, minVal, maxVal)
		if decimals <= 0 then
			v = math.floor(v + 0.5)
		else
			local mult = 10 ^ decimals
			v = math.floor(v * mult + 0.5) / mult
		end
		currentVal = v
		local ratio = (maxVal > minVal) and ((v - minVal) / (maxVal - minVal)) or 0
		fill.Size = UDim2.new(math.clamp(ratio, 0, 1), 0, 1, 0)
		if syncBox ~= false then inputBox.Text = fmtText(v) end
		onChange(v)
	end

	applyValue(initial, true)

	local function commitBox()
		local raw = inputBox.Text:lower()
		if zeroLabel and (raw == zeroLabel:lower() or raw == "inf" or raw == "off") then
			applyValue(minVal, true)
			return
		end
		local parsed = tonumber(raw:match("%-?%d+%.?%d*"))
		if parsed ~= nil then
			applyValue(parsed, true)
		else
			inputBox.Text = fmtText(currentVal)
		end
	end

	inputBox.FocusLost:Connect(commitBox)

	local sliding = false
	bar.MouseButton1Down:Connect(function()
		sliding = true
	end)
	trackConn(UserInputService.InputEnded, function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then sliding = false end
	end)
	trackConn(UserInputService.InputChanged, function(input)
		if sliding and input.UserInputType == Enum.UserInputType.MouseMovement then
			local scale = math.max(uiScale.Scale, 0.01)
			local absX = bar.AbsolutePosition.X
			local absW = math.max(bar.AbsoluteSize.X, 1)
			local r = math.clamp((input.Position.X - absX) / absW, 0, 1)
			if absW <= 1 then
				r = math.clamp(((input.Position.X / scale) - (absX / scale)) / math.max(bar.Size.X.Offset, 1), 0, 1)
			end
			applyValue(minVal + (maxVal - minVal) * r, true)
		end
	end)
end

local aimPage = createPage("Aim")
local espPage = createPage("ESP")
local fovPage = createPage("FOV")
local tracersPage = createPage("Tracers")
local hudPage = createPage("HUD")
local infoPage = createPage("Info")

addToggle(aimPage, "Aimbot Enabled", Aimbot.enabled, function(v)
	Aimbot.enabled = v
end)
addToggle(aimPage, "Always Aim (No Keybind)", Aimbot.alwaysaim, function(v)
	Aimbot.alwaysaim = v
end)
addCycle(aimPage, "Silent Hook Mode", { "Smart", "Strict", "Off" }, Aimbot.silentmode, function(v)
	Aimbot.silentmode = v
end)
addToggle(aimPage, "Hook Mouse.Hit (Strict)", Aimbot.hookmouse, function(v)
	Aimbot.hookmouse = v
end)
addToggle(aimPage, "Pull Mouse Cursor", Aimbot.mousepull, function(v)
	Aimbot.mousepull = v
end)
addCycle(aimPage, "Aim Scope", { "FOV", "180", "360" }, Aimbot.aimscope, function(v)
	Aimbot.aimscope = v
end)
addSlider(aimPage, "Aim Max Distance", 0, 3000, Aimbot.maxdistance, "m", "INF", 0, function(v)
	Aimbot.maxdistance = v
	clearActiveTarget()
end)
addToggle(aimPage, "Ignore Safe Zone (Unaim)", Aimbot.ignoresafezone, function(v)
	Aimbot.ignoresafezone = v
end)
addSlider(aimPage, "Spawn Safe Radius", 0, 120, Aimbot.safezoneradius, "m", "OFF", 0, function(v)
	Aimbot.safezoneradius = v
end)
addToggle(aimPage, "Ignore Allies / Team", Aimbot.ignoreteam, function(v)
	Aimbot.ignoreteam = v
end)
addToggle(aimPage, "Lock To Target", Aimbot.locktotarget, function(v)
	Aimbot.locktotarget = v
end)
addToggle(aimPage, "Check If Alive", Aimbot.checkifalive, function(v)
	Aimbot.checkifalive = v
end)
addToggle(aimPage, "Ignore Walls", Aimbot.ignorewalls, function(v)
	Aimbot.ignorewalls = v
end)

addToggle(espPage, "ESP Text (Always On)", ESP.enabled, function(v)
	ESP.enabled = v
end)
addToggle(espPage, "ESP Show Allies", ESP.showteam, function(v)
	ESP.showteam = v
end)
addToggle(espPage, "Boxes", Boxes.enabled, function(v)
	Boxes.enabled = v
end)
addToggle(espPage, "Boxes Show Allies", Boxes.showteam, function(v)
	Boxes.showteam = v
end)
addToggle(espPage, "Tracers (Char Origin)", Tracers.enabled, function(v)
	Tracers.enabled = v
end)
addToggle(espPage, "Crosshair", Crosshair.enabled, function(v)
	Crosshair.enabled = v
end)

addToggle(fovPage, "FOV Circle", Aimbot.fovenabled, function(v)
	Aimbot.fovenabled = v
end)
addToggle(fovPage, "FOV Always Visible", Aimbot.fovalways, function(v)
	Aimbot.fovalways = v
end)
addCycle(fovPage, "FOV Anchor", { "Center", "Mouse" }, Aimbot.fovmode, function(v)
	Aimbot.fovmode = v
end)
addSlider(fovPage, "FOV Radius", 20, 1000, Aimbot.fovsize, "", nil, 0, function(v)
	Aimbot.fovsize = v
end)

addToggle(tracersPage, "Tracers Enabled", Tracers.enabled, function(v)
	Tracers.enabled = v
end)
addToggle(tracersPage, "Hide Tracers Safe/Unhittable", Tracers.ignoresafezone, function(v)
	Tracers.ignoresafezone = v
end)
addSlider(tracersPage, "Tracer Max Distance", 0, 3000, Tracers.drawdistance, "m", "INF", 0, function(v)
	Tracers.drawdistance = v
end)
addCycle(tracersPage, "Tracer Color", TRACER_COLOR_ORDER, Tracers.colorname, function(v)
	Tracers.colorname = v
end)
addToggle(tracersPage, "Tracers FOV Only", Tracers.fovonly, function(v)
	Tracers.fovonly = v
end)

addSlider(hudPage, "Menu Scale", 0.65, 1.65, uiScaleVal, "x", nil, 2, function(v)
	uiScaleVal = v
	uiScale.Scale = v
	Settings:Set("hud.scale", v)
end)
addToggle(hudPage, "Press Key To Aim (When Not Always)", Aimbot.presstoenable, function(v)
	Aimbot.presstoenable = v
end)
addKeybind(hudPage, "Menu Toggle Key", guiKeybind, function(newKey)
	Settings:Set("hud.keybind", newKey)
	Settings:Save()
end)

local exitBtn = Instance.new("TextButton")
exitBtn.Size = UDim2.new(1, -6, 0, 32)
exitBtn.BackgroundColor3 = WHITE
exitBtn.TextColor3 = Color3.fromRGB(10, 10, 10)
exitBtn.Font = Enum.Font.GothamBold
exitBtn.TextSize = 11
exitBtn.Text = "EXIT & SAVE"
exitBtn.Parent = hudPage
Instance.new("UICorner", exitBtn).CornerRadius = UDim.new(0, 5)

do
	local card = Instance.new("Frame")
	card.Size = UDim2.new(1, -6, 0, 118)
	card.BackgroundColor3 = Color3.fromRGB(18, 18, 18)
	card.Parent = infoPage
	Instance.new("UICorner", card).CornerRadius = UDim.new(0, 5)

	local headerLbl = Instance.new("TextLabel")
	headerLbl.Size = UDim2.new(1, -20, 0, 24)
	headerLbl.Position = UDim2.fromOffset(10, 8)
	headerLbl.BackgroundTransparency = 1
	headerLbl.Text = "AIMHOT // MONO INFO"
	headerLbl.TextColor3 = WHITE
	headerLbl.Font = Enum.Font.GothamBold
	headerLbl.TextSize = 12
	headerLbl.TextXAlignment = Enum.TextXAlignment.Left
	headerLbl.Parent = card

	local ghLbl = Instance.new("TextLabel")
	ghLbl.Size = UDim2.new(1, -20, 0, 22)
	ghLbl.Position = UDim2.fromOffset(10, 36)
	ghLbl.BackgroundTransparency = 1
	ghLbl.Text = "github : https://github.com/slopyydev"
	ghLbl.TextColor3 = VIS_WHITE
	ghLbl.Font = Enum.Font.Gotham
	ghLbl.TextSize = 11
	ghLbl.TextXAlignment = Enum.TextXAlignment.Left
	ghLbl.Parent = card

	local copyBtn = Instance.new("TextButton")
	copyBtn.Size = UDim2.new(0, 160, 0, 28)
	copyBtn.Position = UDim2.fromOffset(10, 68)
	copyBtn.BackgroundColor3 = WHITE
	copyBtn.TextColor3 = Color3.fromRGB(10, 10, 10)
	copyBtn.Font = Enum.Font.GothamBold
	copyBtn.TextSize = 11
	copyBtn.Text = "COPY GITHUB URL"
	copyBtn.Parent = card
	Instance.new("UICorner", copyBtn).CornerRadius = UDim.new(0, 5)

	copyBtn.MouseButton1Click:Connect(function()
		local clip = setclipboard or toclipboard or (Clipboard and Clipboard.set)
		if type(clip) == "function" then
			pcall(clip, "https://github.com/slopyydev")
			copyBtn.Text = "COPIED"
			task.delay(1.2, function()
				if copyBtn then copyBtn.Text = "COPY GITHUB URL" end
			end)
		else
			copyBtn.Text = "NO CLIPBOARD API"
			task.delay(1.2, function()
				if copyBtn then copyBtn.Text = "COPY GITHUB URL" end
			end)
		end
	end)
end

pages["Aim"].Visible = true
tabButtons["Aim"].BackgroundColor3 = WHITE
tabButtons["Aim"].TextColor3 = Color3.fromRGB(10, 10, 10)

trackConn(UserInputService.InputBegan, function(input, processed)
	if processed or listeningKeybind then return end
	local codeName = (input.KeyCode ~= Enum.KeyCode.Unknown) and input.KeyCode.Name or input.UserInputType.Name
	if codeName == guiKeybind then
		mainFrame.Visible = not mainFrame.Visible
		if shared.ah8 then shared.ah8.visible = mainFrame.Visible end
	end
end)

-- -------------------------------------------------------------------------
-- Loops & Cleanup
-- -------------------------------------------------------------------------
local alive = true
local renderBindName = "AH8_Visuals_" .. uid
local boundRender = false
pcall(function()
	RunService:BindToRenderStep(renderBindName, Enum.RenderPriority.Camera.Value + 1, function()
		if not alive then return end
		stepVisuals()
		statusBadge.Text = string.format("HK:%s (%d)", hookInstalled and "ON" or "OFF", hookHits)
	end)
	boundRender = true
end)
if not boundRender then
	trackConn(RunService.RenderStepped, function()
		if not alive then return end
		stepVisuals()
		statusBadge.Text = string.format("HK:%s (%d)", hookInstalled and "ON" or "OFF", hookHits)
	end)
end
trackConn(RunService.Heartbeat, function()
	if alive then pcall(stepAimbot) end
end)

task.spawn(function()
	while alive do
		refreshAllyCache()
		refreshSafeZones()
		refreshSafeCache()
		updateSelfRoot(World.getcharacter(localPlayer))
		task.wait(0.75)
	end
end)

task.spawn(function()
	while alive do
		Settings:Save()
		task.wait(5)
	end
end)

local ah8
ah8 = {
	uid = uid,
	enabled = true,
	visible = true,
	targetPart = nil,
	targetPos = nil,
	show = function()
		mainFrame.Visible = true
		ah8.visible = true
	end,
	hide = function()
		mainFrame.Visible = false
		ah8.visible = false
	end,
	toggle = function()
		mainFrame.Visible = not mainFrame.Visible
		ah8.visible = mainFrame.Visible
	end,
	close = function()
		if not alive then return end
		alive = false
		aimStopped = true
		clearActiveTarget()
		pcall(function()
			RunService:UnbindFromRenderStep(renderBindName)
		end)
		for _, conn in ipairs(connections) do
			pcall(function()
				conn:Disconnect()
			end)
		end
		table.clear(connections)
		if fovCircle then
			pcall(function()
				fovCircle:Remove()
			end)
		end
		if watermarkText then
			pcall(function()
				watermarkText:Remove()
			end)
		end
		if chH then
			pcall(function()
				chH:Remove()
			end)
		end
		if chV then
			pcall(function()
				chV:Remove()
			end)
		end
		for plr in pairs(tracerMap) do removePlayerVisuals(plr) end
		for plr in pairs(guiEspMap) do removePlayerVisuals(plr) end
		for plr in pairs(guiBoxMap) do removePlayerVisuals(plr) end
		pcall(function()
			espGui:Destroy()
		end)
		Settings:Save()
		screenGui:Destroy()
		shared.ah8 = nil
	end,
}

exitBtn.MouseButton1Click:Connect(function()
	ah8:close()
end)
shared.ah8 = ah8
