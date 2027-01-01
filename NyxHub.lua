--══════════════════════════════════════════════════════════════════════
--  NYX HUB · Aimbot + ESP · UI própria (estilo Rayfield) · AMOLED
--
--  FIX ESP (medido nos prints, tela 2340x1080, Delta):
--   1. O overlay de Drawing do executor desenha deslocado:
--        pixel_real = coord_drawing + (-79, +78)
--      (79px = cutout/safe area à esquerda; 78px = barra de navegação
--      embaixo). O offset é medido em runtime comparando ViewportSize
--      (px físicos) com ScreenGui.AbsoluteSize (unidades de GUI, que no
--      mobile são escaladas pela densidade — 2.8x nesse aparelho) e é
--      somado em TODA coordenada de Drawing: FOV, box e tracer.
--   2. A box usava só part.Position (centro das partes) → saía 43x96px
--      num boneco de ~63x133px. Agora projeta os 8 cantos de cada
--      BasePart (CFrame * ±Size/2) e a caixa encaixa no corpo inteiro.
--   3. A janela era dimensionada com ViewportSize (px físicos) como se
--      fossem unidades de GUI → 540x420 unidades = 1512x1176px, maior
--      que a tela de 1080px. Agora usa ScreenGui.AbsoluteSize.
--   4. Wall check do aimbot se auto-bloqueava: o raycast batia na
--      própria parte do alvo. O personagem do alvo agora é excluído.
--══════════════════════════════════════════════════════════════════════

local Players          = game:GetService("Players")
local Workspace        = game:GetService("Workspace")
local RunService       = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService     = game:GetService("TweenService")
local GuiService       = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer
local Camera      = Workspace.CurrentCamera

-- Jogo 2 = placeId 136402012039736 (sistema "Blaster"/R1). O tiro hitscan
-- e Workspace:Spherecast(origin, radius, dir*range, params) com
-- params.CollisionGroup == "ShotRaycast", dentro de castRays; o cliente
-- monta os hits {rayIndex, humanoidIndex, HitPartCodec.encode(part)} e
-- manda no Gun_Shoot junto com o chrono sample do alvo. Redirecionar o
-- Spherecast faz o proprio castRays reportar o alvo.
local IS_G2 = game.PlaceId == 136402012039736

-- Jogo 3 = placeId 84305192589317 ("Remastered" shooter). O tiro e hitscan
-- no WeaponController.fireGun: origin/look da Camera -> castShot
-- (Workspace:Raycast) -> FireWeapon:FireServer("Main", origin, dir, info)
-- com Hit/Position/Normal/Local/Size/Seen/FireTime/Look. O server refaz o
-- traco/lag-comp com FireTime+Seen. O look tambem vai em Pov.LookUpdate
-- (frames de 33 bytes) e AimSample (0.2s). Silent aim = flick da Camera
-- no inicio do fireGun (PlaySound "Fire" -> equippedModel:FindFirstChild
-- ("Fire")), restaurada antes do FireServer, + patch dos angulos nos
-- buffers do Pov/AimSample em volta do FireTime.
local IS_G3 = game.PlaceId == 84305192589317

-- Jogo 4 = placeId 113891000465384 (arco / lanca / blowgun / melee).
-- Tiro e "claim" validado no server:
--   CombatShoot   {seq,t,slot,origin,dir,draw,ammo}
--   CombatShotHit {seq,hitT,point,claim={ref,part,point}}
--   CombatSwing   {seq,t,slot,origin,dir,claim}
-- Silent aim (hook FireServer do CombatShoot): troca dir por balistica
-- (gravity + lead com Strike.shot) e forja o CombatShotHit no hitT; o
-- claim original do cliente e engolido. Kill aura manda CombatSwing no
-- ritmo do Strike.profile com claim no alvo, sozinha e de longe (sem
-- prender no reach da arma). Hitbox expander do G4 usa hitzones
-- invisiveis (Anchored/CanQuery) sem redimensionar o corpo.
local IS_G4 = game.PlaceId == 113891000465384

-- Jogo 5 = placeId 74508332293360 (Framework FPS: ShotClient/Gun). Tiro:
-- ShotClient.FireGun -> ShotTrace.Cast -> Workspace:Raycast(origin, look*Range,
-- params CollisionGroup "BulletsAndProjectiles"), Range 300; resolve alvo e
-- manda WeaponFire {Origin, EndPos, HitPart, ClientTime} — sem direcao/aim.
-- Server valida endpoint/parte/origem/LOS/lagcomp (HitValCodes), nao valida
-- a direcao da mira. Silent aim = trocar o dir do Raycast pro alvo.
local IS_G5 = game.PlaceId == 74508332293360

-- Jogo 6 = placeId 102368661723518 (arena de espadas "WC": forja, remotes
-- Swing/Block/Special/Dash/Sprint/Track/HitReport/Craft/Equip/Sync/Reveal).
--   Ataque: trySwing -> Swing:FireServer(aimPoint, swingId); ~hit (Moves.combo)
--   depois, WCFX.localHits(character, moveset) testa cada char/Workspace.Bots
--   com attr InArena e manda HitReport:FireServer(hits, {up,air}, swingId).
--   O hitbox do localHits e uma caixa na frente do HRP: range/arc do
--   Movesets[moveset] + 3 + attr HitRadius (x/z) e 6.5 + attr HitHeight (y).
--   Logo: hitbox expander = setar attrs HitRadius/HitHeight nos alvos.
--   Kill aura = Attack(true) do proprio jogo + HitReport com todos os alvos
--   no raio (hook) + shared.WCAimPoint apontando pro mais perto.
--   Forja: Craft("begin", {3..4 elementos}) -> Reveal ("beat", token, idx,
--   zone, start, heat) -> Craft("strike", token, idx, serverNow) no pico ->
--   Reveal ("choices", token, choices, elements, heat) -> Craft("choose",
--   token, idx) -> Reveal ("weapon", key, isNew) -> Equip(key, 1).
local IS_G6 = game.PlaceId == 102368661723518

-- Jogo 7 = placeId 98460615002477 ("Make Anything": misturar itens na
-- board pra descobrir receitas). Tudo que a automação precisa está no
-- cliente: ItemData (ReplicatedStorage.Shared) tem Items[id] = {n=nome,
-- t=tier}, Recipes["a,b"] = resultado (Key ordena a<=b), IsBase, Starters
-- (Fire/Water/Earth/Air) e Unlocks (Life@3, Metal@10, Cold@22, Magic@37,
-- Time@55, Space@100 achados), Combine(a,b). GetState devolve {found={ids},
-- pw, pwAt, ...}; Merge(a,b) devolve {ok=true, count=...}. A board local
-- é só UI: o server valida a receita e grava a descoberta no Merge, então
-- o auto make chama Merge direto, em fila (mesma política de retry do
-- serverMerge do jogo), espelhando o found local.
local IS_G7 = game.PlaceId == 98460615002477

-- Jogo 8 = placeId 100528969248837 (luta corpo a corpo + craft de
-- habilidades com fundamentais). O cliente fala com o server pelo
-- BridgeKet (ReplicatedStorage.Modules.Packages.BridgeKet): RemoteEvent
-- Combat ("M1"/"M1Hit"/"Block"/"Dash"), Ability ("Use"/...), Funnel
-- ("Crafting"/"Picked") e UM RemoteFunction compartilhado, onde o nome do
-- bridge vai como 1o argumento: InvokeServer("Crafting", "Craft", id) /
-- ("Crafting", "SetLoadout", {3 slots}) = {Ok, Reason="slow_down"|...}.
--   M1: CombatController.SetPunchHeld(true) repete M1 no Heartbeat; o
--   cliente resolve o golpe em localHitbox (CombatConfig.M1.HitboxSize em
--   volta de Authority.Seen(root) * CFrame.new(0,0,-HitboxOffset)) e manda
--   Combat("M1Hit", {Targets, Punch, Swing}) depois de M1.Startup (0.18s),
--   só se achou alguém. Reach do M1 = 14 (server valida à parte). O loop
--   do localHitbox dá break no 1o alvo repetido/inválido, então o hub
--   completa o M1Hit com todos os alvos válidos da aura/caixa e manda um
--   M1Hit próprio quando o do jogo não sai.
--   Craft: CraftingData.Recipes (todos os pares/triplas dos 14
--   fundamentais; Mind ativo no MindSwitch), retry 4x a cada 1.1s no
--   slow_down, não gasta fundamentais; DataController.Data tem
--   owned_fundamentals, crafted_abilities e hotbar (3 slots).
local IS_G8 = game.PlaceId == 100528969248837

-- Jogo 9 = placeId 83773345859628 (arremesso de adagas). Fluxo do cliente
-- (Players.LocalPlayer.PlayerScripts.DaggerTeleport):
--   throwDagger: computeThrowArgs usa a Camera -> throwCF = CFrame.new(root,
--   aimPoint); predictThrow roda clientAimAssist (Config.ASSIST_ANGLE 3.5,
--   ASSIST_MAX_MISS 16, ASSIST_STRENGTH 0.75, ASSIST_LOS) + targetSpherecast
--   (Config.hitRadiusFor = 3.6 mobile / 2 pc / 3 console) e devolve
--   claim = {origin, aim, part, pos, land, landPart, fx}; o throw manda
--   DaggerThrowEvent:FireServer(props, throwCF, aimPoint, token, camCF,
--   aimActive, claim, headLook). O server valida o claim (slacks
--   CLIENT_HIT_LINE_SLACK=3, PART_SLACK=3, ORIGIN_SLACK=25...), confirma
--   por DaggerStickEvent("hit", windup, nome, alvo, token) e recusa por
--   ("claimfail", token). Adaga grudada em jogador -> v_u_78=true e o botão
--   vira teleporte: DaggerTeleportEvent:FireServer(true) = 40 de dano
--   (DMG_TELEPORT; DMG_STICK=10 do acerto). O jogo expõe
--   _G.DaggerTriggerThrowOnly (só arremessa; cancela voadora/grudada antes,
--   respeita cooldown 0.725 e o estado local) e _G.DaggerTriggerTeleport.
--   Hub: o auto attack chama _G.DaggerTriggerThrowOnly no intervalo e o hook
--   do __namecall reescreve o payload do DaggerThrowEvent pro alvo escolhido
--   (throwCF/aimPoint no alvo + claim com part/pos/origin/aim/sg iguais ao
--   predictThrow, sem mexer na câmera). O hitbox expander (ímã) faz o mesmo
--   pra qualquer alvo dentro do raio ao redor da mira e muta
--   Config.hitRadiusFor/crowHitRadiusFor/ASSIST_* (aim assist + predição
--   locais). Teleporte no acerto via _G.DaggerTriggerTeleport quando o
--   DaggerStickEvent confirma "hit". Fallback sem _G: FireServer direto.
local IS_G9 = game.PlaceId == 83773345859628
-- Jogo 10: futebol 1v1 (duelo de pênaltis: um chuta, o outro é goleiro).
-- Global (sem local): o chunk principal está no teto de 200 locals.
NYX_IS_G10 = game.PlaceId == 109422821989502
-- Jogo 11: Exam Anomalies (ESP anomalias + auto run do RedEye). Global
-- pelo mesmo motivo do G10 (teto de 200 locals no chunk principal).
NYX_IS_G11 = game.PlaceId == 70697128737899
-- Jogo 12: arena de luta (placeId 94217045453265): auto attack,
-- auto dodge, auto block (parry) e hitbox expander no impacto.
-- Global pelo mesmo motivo do G10/G11 (teto de 200 locals).
NYX_IS_G12 = (function()
	local function is(p)
		if p == nil then return false end
		return p == 94217045453265
			or p == 100484168444874
			or p == 105077286193224
			or p == 73442784861528
			or p == 107083982238164
			or p == 130103732127370
			or p == 120123860970032
			or p == 93870717579227
			or p == 96198252780526
			or p == 139595120953321
			or p == 106933483045037
			or p == 95525081771765
			or p == 117846642189388
			or p == 104769550584081
			or p == 115962734269385
			or p == 129414237730485
	end
	if is(game.PlaceId) then return true end
	-- mesma universo (GameId): cobre lobby, duelo reservado, event hub e matchmaking
	local gid = game.GameId
	return gid == 9051406594 or gid == 7169816995 or gid == 9687615739
end)()

-- Jogo 13: FootballShot (futebol 1v1, placeId 79977242861563): auto
-- chute com curva (RequestShot), auto defesa do goleiro (RequestDive) e
-- ESP da trajetoria prevista da bola (ShotMath.Position). Global pelo
-- mesmo motivo do G10/G11/G12 (teto de 200 locals).
NYX_IS_G13 = game.PlaceId == 79977242861563
-- Jogo 14: Timebomb Duels [Alpha] (placeId 11379739543): hitbox expander
-- local nas hitboxes que o jogo reconhece (membros R6 + Handle da bomba).
-- Global pelo mesmo motivo do G10..G13 (teto de 200 locals).
NYX_IS_G14 = game.PlaceId == 11379739543
-- Jogo 15: futebol 1v1 (placeId 90239676899561): auto chute com curva e
-- forca (Swipe + KickTypes + ShotRequest), auto defesa do goleiro
-- (KickTypes.encodeDive + DiveRequest) e ESP da trajetoria (BallSim).
-- Global pelo mesmo motivo do G10..G14 (teto de 200 locals).
NYX_IS_G15 = game.PlaceId == 90239676899561
-- Jogo 16: STICK BATTLES (placeId 136372246050123 / universe 7691800287):
-- auto kill (Tool Activate), auto eat (WeaponManager RF.EatHeads) e
-- hitbox expander (reach no golpe). Global pelo mesmo motivo do G10..G15.
-- Alem dos ids, detecta pela arvore do Knit (WeaponManager com RF.EatHeads
-- e RF.UseAbility), que so existe nesse jogo: se mudarem place/universe,
-- nao quebra.
NYX_IS_G16 = (game.PlaceId == 136372246050123) or (game.GameId == 7691800287)
;(function()
	if NYX_IS_G16 then return end
	local okS, services = pcall(function()
		local lib = game:GetService("ReplicatedStorage"):FindFirstChild("Library")
		local knit = lib and lib:FindFirstChild("Knit")
		local inner = knit and knit:FindFirstChild("Knit")
		return inner and inner:FindFirstChild("Services")
	end)
	if not okS or not services then return end
	local wm = services:FindFirstChild("WeaponManager")
	local rf = wm and wm:FindFirstChild("RF")
	NYX_IS_G16 = rf ~= nil and rf:FindFirstChild("EatHeads") ~= nil and rf:FindFirstChild("UseAbility") ~= nil
end)()

while not Camera do
	task.wait(0.1)
	Camera = Workspace.CurrentCamera
end

Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
	if Workspace.CurrentCamera then Camera = Workspace.CurrentCamera end
end)

--───────────────────────────── CONFIG ─────────────────────────────

local Config = {
	Aimbot = {
		Enabled   = false,
		Part      = "Head",
		FOV       = 130,
		Speed     = 0.30,
		TeamCheck = true,
		WallCheck = true,
		ShowFOV   = true,
	},
	Silent = {
		Enabled = false,
	},
	KillAura = {
		Enabled = false,
	},
	Expand = {
		Enabled  = false,
		Factor   = 1.6,
		HeadOnly = false,
	},
	Skin = {
		Enabled = false,
		Main    = nil,
		Knife   = nil,
	},
	ESP = {
		Box       = false,
		Tracer    = false,
		Highlight = false,
		TeamCheck = true,
	},
	Chests = {
		Enabled = false,
	},
	-- Jogo 6 (arena WC): kill aura pelo HitReport, hitbox expander via
	-- attrs HitRadius/HitHeight e auto craft (forja) da melhor arma.
	WcAura = {
		Enabled = false,
		Range   = 12,
	},
	WcBlock = {
		Enabled = false,
		Range   = 18,
	},
	WcHit = {
		Enabled = false,
		Radius  = 5,
		Height  = 2,
	},
	WcCraft = {
		Enabled = false,
		Loop    = true,
		Equip   = true,
		Mode    = "Maior DPS",
		Delay   = 2,
	},
	-- Jogo 7 (Make Anything): mistura sozinho os itens ainda não
	-- descobertos (Target = 0) ou só o caminho até o item alvo.
	AutoMake = {
		Enabled = false,
		Delay   = 0.5,
		Target  = 0,
	},
	-- Jogo 8 (luta + craft): kill aura (M1 automático + alvos extras no
	-- M1Hit + auto-face), hitbox expander do M1 e auto craft da melhor
	-- habilidade possível com os fundamentais possuídos.
	G8Aura = {
		Enabled = false,
		Range   = 14,
		Face    = true,
		Players = true,
	},
	G8Hit = {
		Enabled = false,
		Size    = 12,
		Offset  = 4,
	},
	G8Craft = {
		Enabled = false,
		Equip   = true,
		Delay   = 1.6,
	},
	-- Jogo 9 (adagas): auto attack (arremessa sozinho no inimigo mais perto
	-- da mira, com teleporte no acerto pra dar os 40 de dano) e hitbox
	-- expander (ímã: alvo dentro do raio ao redor da mira vira acerto).
	G9Attack = {
		Enabled  = false,
		Range    = 300,
		FOV      = 60,
		Interval = 0.8,
		Wall     = true,
		Teleport = true,
	},
	G9Hit = {
		Enabled     = false,
		Radius      = 12,
		IgnoreWalls = false,
	},
	-- Jogo 10 (futebol 1v1): auto save, mostrar alcance (ReachDebug),
	-- ESP trajetória, auto shoot e auto curve (curva no chute manual). O
	-- estado do jogo (State) manda; nada de hook.
	G10Save = {
		Enabled = false,
		Windup  = false,
	},
	G10Reach = {
		Show    = false,
	},
	G10Traj = {
		Enabled = true,
	},
	G10Shoot = {
		Enabled = false,
		Delay   = 0.25,
		Margin  = 0.8,
		Swerve  = true,
	},
	G10Curve = {
		Enabled = false,
		-- % da força (held/StrikeMax) que o release do hub manda: 100 = jogo
		-- normal (power 1, reach 1.5); menor = power menor, curva maior
		-- (power 0 → reach 3.0) e vôo mais lento.
		Power = 100,
	},
	-- só contra bot: auto-fila 1v1 no lobby e sai no loading (antes de
	-- começar) quando o adversário é humano; contra bot joga normal.
	G10Bot = {
		Enabled = false,
	},
	-- Jogo 11 (Exam Anomalies): ESP das anomalias (aluno com atributo
	-- Anomaly no SeatAnchor → contorno do Highlight, sem preenchimento e
	-- sem texto) e auto run do RedEye (desvia, pula, abaixa e empurra a
	-- mão sozinho).
	G11Anom = {
		Enabled = false,
	},
	G11Run = {
		Enabled = false,
	},
	-- Jogo 12 (arena de luta): auto attack pelo ActionManager do jogo,
	-- auto dodge/block no RegisterImpact (resolucao do cliente) e
	-- hitbox expander trocando o CFrame do RequestHitboxOnImpact.
	G12Attack = {
		Enabled  = false,
		Range    = 60,
		Mode     = "Light",
		Ultimate = true,
		Face     = true,
		Crit     = true,
		Branch   = true,
		FreeMove = true,
	},
	G12Dodge = {
		Enabled = false,
		Window  = 0.35,
	},
	G12Block = {
		Enabled = false,
		Window  = 0.4,
		Parry   = true,
	},
	G12Hit = {
		Enabled = false,
		Range   = 80,
	},
	-- Jogo 13 (FootballShot, futebol 1v1): auto chute com curva
	-- (RequestShot + ShotMath.Analyze), auto defesa do goleiro
	-- (RequestDive + KeeperMath) e ESP da trajetoria da bola.
	G13Shot = {
		Enabled = false,
		Curve   = true,
		Aim     = "Far",
		Height  = "Low",
		Power   = 100,
		Wait    = true,
		WaitMax = 4,
	},
	G13Defense = {
		Enabled = false,
		Lead    = 0.05,
	},
	G13Traj = {
		Enabled = true,
		Mark    = true,
	},
	-- Jogo 14 (Timebomb Duels): hitbox expander nas hitboxes que o jogo
	-- reconhece (membros R6 via Humanoid:GetLimb + Handle de Tool, ex.
	-- BombHandle). O hitbox e um clone invisivel maior soldado na parte;
	-- a parte original nao e tocada (aparencia/colisao ficam iguais).
	-- Reach = hitbox da bomba: com a bomba na mao e o inimigo dentro de
	-- ReachRange, o pacote de posicao (CharacterReplicator.UpdateCFrame)
	-- sai com o CFrame do alvo; o servidor registra o contato e faz o passe
	-- sem mover o personagem no cliente.
	G14Hit = {
		Enabled    = false,
		Scale      = 6,
		Dummies    = true,
		Outline    = false,
		Reach      = true,
		ReachRange = 10,
	},
	-- Jogo 14: ESP so na partida (Status InDuel/InFFA) e so inimigos
	-- (lado oposto da arena no duelo; todo mundo menos eu no FFA).
	G14Esp = {
		Enabled   = false,
		Box       = true,
		Tracer    = true,
		Highlight = false,
		Info      = true,
	},
	-- Jogo 15 (futebol 1v1, placeId 90239676899561): porte do
	-- KeeperDuel_RS v11 — auto chute (Swipe.synthesize -> encodeShot ->
	-- ShotRequest, curva e forca maximas 1.0), auto defesa do goleiro
	-- (encodeDive -> DiveRequest + KeeperAim), ESP da trajetoria
	-- (Match.shotFrames + Track + Pitch.toWorld) e auto curva no chute
	-- manual (hook do ShotRequest.FireServer).
	G15Shot = {
		Enabled     = false,
		AutoCurve   = true,
		CurveAmount = 100,
		Power       = 100,
	},
	G15Defense = {
		Enabled = false,
	},
	G15Traj = {
		Enabled = true,
	},
	-- Jogo 16 (STICK BATTLES, placeId 136372246050123): auto kill (equipa o
	-- stick tag Weapon, encara, segue e chama tool:Activate()), auto eat
	-- (WeaponManager RF.EatHeads no intervalo) e hitbox expander (reach no
	-- golpe: encosta o personagem no alvo dentro de Hit.Reach antes do
	-- Activate). Delay/Reach em segundos/studs.
	G16Kill = {
		Enabled = false,
		Range   = 60,
		Delay   = 0.2,
		Chase   = true,
		Face    = true,
	},
	G16Eat = {
		Enabled = false,
		Delay   = 0.5,
	},
	G16Hit = {
		Enabled = false,
		Reach   = 14,
	},
	-- nil = detecta sozinho pelo cutout/insets.
	-- Se em outro aparelho continuar torto, fixe o valor.
	-- Ex. no aparelho dos prints: Vector2.new(79, -78)
	DrawOffsetManual = nil,
}

--───────────────────────────── CONFIG FILE ────────────────────────
-- save/load/delete das configuracoes (executor: writefile/readfile/
-- isfile/delfile + HttpService JSON). Carrega no boot ANTES da UI, e a
-- UI usa Config como valor inicial de cada controle.
-- Config por jogo: arquivo pelo GameId (universo), NAO por placeId.
-- Um jogo com lobby + duelo/arena/partida em places diferentes compartilha
-- o mesmo arquivo; config de um jogo nao vaza pro outro.
local cfgGid = game.GameId
local cfgKey
if cfgGid ~= nil and tonumber(cfgGid) ~= nil and tonumber(cfgGid) ~= 0 then
	cfgKey = "gid_" .. tostring(cfgGid)
else
	cfgKey = "place_" .. tostring(game.PlaceId)
end
local CfgIO = { loaded = false, file = "NyxHub_config_" .. cfgKey .. ".json", legacy = {} }
do
	local seen = { [CfgIO.file] = true }
	local function addLegacy(f)
		if not seen[f] then seen[f] = true; CfgIO.legacy[#CfgIO.legacy + 1] = f end
	end
	-- arquivo antigo por placeId do lugar atual (migra ao carregar)
	addLegacy("NyxHub_config_" .. tostring(game.PlaceId) .. ".json")
	-- places conhecidos do G12, caso a config antiga tenha sido salva em outro
	if NYX_IS_G12 then
		local legs = {
			94217045453265, 100484168444874, 105077286193224,
			73442784861528, 107083982238164, 130103732127370,
			120123860970032, 93870717579227, 96198252780526,
			139595120953321, 106933483045037, 95525081771765,
			117846642189388, 104769550584081, 115962734269385, 129414237730485,
		}
		for i = 1, #legs do addLegacy("NyxHub_config_" .. tostring(legs[i]) .. ".json") end
	end
end

function CfgIO.http()
	local ok, hs = pcall(function() return game:GetService("HttpService") end)
	if ok and hs then return hs end
	return nil
end

function CfgIO.copy(t)
	local out = {}
	for k, v in pairs(t) do
		local tv = type(v)
		if tv == "boolean" or tv == "number" or tv == "string" then
			out[k] = v
		elseif tv == "table" then
			out[k] = CfgIO.copy(v)
		end
	end
	return out
end

function CfgIO.merge(dst, src)
	if type(src) ~= "table" then return end
	for k, v in pairs(src) do
		local dv = dst[k]
		local tv = type(v)
		if dv == nil and (k == "Main" or k == "Knife") and tv == "string" then
			dst[k] = v -- Skin.Main / Skin.Knife (default nil)
		elseif type(dv) == tv then
			if tv == "table" then
				CfgIO.merge(dv, v)
			elseif tv == "number" or tv == "boolean" or tv == "string" then
				dst[k] = v
			end
		end
	end
end

function CfgIO.hasFile()
	if type(isfile) ~= "function" then return false end
	local ok, ex = pcall(isfile, CfgIO.file)
	return ok and ex == true
end

function CfgIO.load()
	if type(readfile) ~= "function" or type(isfile) ~= "function" then return false end
	local src = CfgIO.file
	local okE, ex = pcall(isfile, src)
	if not (okE and ex == true) and type(CfgIO.legacy) == "table" then
		for i = 1, #CfgIO.legacy do
			local f = CfgIO.legacy[i]
			local okL, exL = pcall(isfile, f)
			if okL and exL == true then src = f; break end
		end
	end
	local okR, txt = pcall(readfile, src)
	if not okR or type(txt) ~= "string" or #txt == 0 then return false end
	local hs = CfgIO.http()
	if not hs then return false end
	local okD, data = pcall(function() return hs:JSONDecode(txt) end)
	if not okD or type(data) ~= "table" then return false end
	CfgIO.merge(Config, data)
	if src ~= CfgIO.file then pcall(CfgIO.save) end
	return true
end

function CfgIO.save()
	if type(writefile) ~= "function" then return false end
	local hs = CfgIO.http()
	if not hs then return false end
	local okE, enc = pcall(function() return hs:JSONEncode(CfgIO.copy(Config)) end)
	if not okE or type(enc) ~= "string" then return false end
	return (pcall(writefile, CfgIO.file, enc))
end

function CfgIO.delete()
	if type(delfile) ~= "function" then return false end
	local okAll = true
	local function rm(f)
		if type(isfile) == "function" then
			local okE, ex = pcall(isfile, f)
			if not (okE and ex == true) then return end
		end
		if not (pcall(delfile, f)) then okAll = false end
	end
	rm(CfgIO.file)
	if type(CfgIO.legacy) == "table" then
		for i = 1, #CfgIO.legacy do rm(CfgIO.legacy[i]) end
	end
	return okAll
end

CfgIO.loaded = CfgIO.load()

--───────────────────────────── HELPERS ────────────────────────────

local function sameG2Team(pl)
	-- R1 nao usa Player.Team: usa MatchGroupId + MatchTeamId
	local okG, pg = pcall(function() return pl:GetAttribute("MatchGroupId") end)
	local okL, lg = pcall(function() return LocalPlayer:GetAttribute("MatchGroupId") end)
	if not (okG and okL) or pg == nil or lg == nil or pg ~= lg then return false end
	local okT, pt = pcall(function() return pl:GetAttribute("MatchTeamId") end)
	local okU, lt = pcall(function() return LocalPlayer:GetAttribute("MatchTeamId") end)
	if okT and okU and pt ~= nil and lt ~= nil then return pt == lt end
	return true
end

-- Jogo 3: Player attrs "Team"/"MatchID"; bots em workspace.TutorialBots
-- com attrs "BotTeam"/"MatchID" (mesma regra do ricochetTargets/canStab).
local function g3Attr(inst, key)
	if not inst then return nil end
	local ok, v = pcall(function() return inst:GetAttribute(key) end)
	if ok then return v end
	return nil
end

local function sameG3Team(pl)
	local lt = g3Attr(LocalPlayer, "Team")
	local pt = g3Attr(pl, "Team")
	if lt ~= nil and pt ~= nil then return lt == pt end
	if pl.Team ~= nil and LocalPlayer.Team ~= nil then return pl.Team == LocalPlayer.Team end
	return false
end

local function g3SameMatch(pl)
	local lm = g3Attr(LocalPlayer, "MatchID")
	local pm = g3Attr(pl, "MatchID")
	if lm ~= nil and pm ~= nil then return lm == pm end
	return true
end

local function g3BotEnemy(char)
	local lt = g3Attr(LocalPlayer, "Team")
	local bt = g3Attr(char, "BotTeam")
	if lt ~= nil and bt ~= nil and bt == lt then return false end
	local lm = g3Attr(LocalPlayer, "MatchID")
	local bm = g3Attr(char, "MatchID")
	if lm ~= nil and bm ~= nil and lm ~= bm then return false end
	return true
end

local function sameG5Team(pl)
	-- Framework do G5: Player attrs "_Team"/"_MatchId"/"PracticeMode".
	-- PracticeMode: outros Players nao sao vitimas (ShotTargets.Resolve -> nil).
	if g3Attr(LocalPlayer, "PracticeMode") == true then return true end
	-- estrutura do AimAssist do jogo: Workspace.Characters/<Time>/<Char>
	local lc = LocalPlayer.Character
	local lf = lc and lc.Parent
	local cf = lf and lf.Parent
	if lf and cf and cf.Name == "Characters" and cf.Parent == Workspace then
		local pc = pl.Character
		local pf = pc and pc.Parent
		if pf == lf then return true end
		if pf and pf.Parent == cf then return false end
	end
	local lt = g3Attr(LocalPlayer, "_Team")
	if lt == nil then return false end
	if g3Attr(pl, "_Team") == lt then return true end
	local lm = g3Attr(LocalPlayer, "_MatchId")
	local pm = g3Attr(pl, "_MatchId")
	if lm ~= nil and pm ~= nil and lm ~= pm then return true end
	return false
end

local function isEnemy(player, teamCheck)
	if player == LocalPlayer then return false end
	if NYX_IS_G10 then
		local g10 = rawget(_G, "__NyxG10")
		if g10 and g10.isEnemy then
			local ok, r = pcall(g10.isEnemy, player, teamCheck)
			return ok and r == true
		end
		return false
	end
	if NYX_IS_G11 then return false end
	if IS_G9 then
		-- G9: so quem esta na mesma partida/treino, vivo e de time diferente
		local lp = LocalPlayer
		local myId = lp:GetAttribute("MatchId") or lp:GetAttribute("TrainId")
		local pId = player:GetAttribute("MatchId") or player:GetAttribute("TrainId")
		if myId ~= nil or pId ~= nil then
			if myId ~= pId then return false end
		end
		if player:GetAttribute("DownAt") ~= nil or player:GetAttribute("Eliminated") then return false end
		if teamCheck then
			local mt = lp:GetAttribute("MatchTeam")
			local pt = player:GetAttribute("MatchTeam")
			if mt ~= nil and pt ~= nil and mt == pt then return false end
		end
		return true
	end
	if teamCheck then
		if player.Team ~= nil and player.Team == LocalPlayer.Team then
			return false
		end
		if IS_G2 and sameG2Team(player) then return false end
		if IS_G3 and (sameG3Team(player) or not g3SameMatch(player)) then return false end
		if IS_G5 and sameG5Team(player) then return false end
	end
	return true
end

local function getCharacter(player)
	local char = player.Character
	if not char then return nil end
	local hum = char:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then return nil end
	return char
end

local function resolvePart(char, name)
	if name == "Torso" then
		return char:FindFirstChild("UpperTorso")
			or char:FindFirstChild("Torso")
			or char:FindFirstChild("LowerTorso")
			or char:FindFirstChild("HumanoidRootPart")
	end
	return char:FindFirstChild(name) or char:FindFirstChild("HumanoidRootPart")
end

-- ViewportSize e WorldToViewportPoint vêm em pixels físicos (2340x1080).
local function getScreenCenter()
	local vp = Camera.ViewportSize
	return Vector2.new(vp.X * 0.5, vp.Y * 0.5)
end

local function worldToScreen(pos, requireOnScreen)
	local sp, onScreen = Camera:WorldToViewportPoint(pos)
	if sp.Z <= 0 then return nil, false end
	if requireOnScreen and not onScreen then return nil, false end
	return Vector2.new(sp.X, sp.Y), true
end

-- Bounding box da silhueta: projeta os 8 cantos de cada BasePart.
local function screenBounds(char)
	local minX, minY = math.huge, math.huge
	local maxX, maxY = -math.huge, -math.huge
	local found = false

	for _, part in ipairs(char:GetChildren()) do
		if part:IsA("BasePart") then
			local cf   = part.CFrame
			local half = part.Size * 0.5
			for _, sx in ipairs({ -1, 1 }) do
				for _, sy in ipairs({ -1, 1 }) do
					for _, sz in ipairs({ -1, 1 }) do
						local world = cf * Vector3.new(sx * half.X, sy * half.Y, sz * half.Z)
						local sp    = Camera:WorldToViewportPoint(world)
						if sp.Z > 0 then
							found = true
							if sp.X < minX then minX = sp.X end
							if sp.X > maxX then maxX = sp.X end
							if sp.Y < minY then minY = sp.Y end
							if sp.Y > maxY then maxY = sp.Y end
						end
					end
				end
			end
		end
	end

	if not found then return nil end
	return minX, minY, maxX, maxY
end

--────────────────────── OFFSET DO DRAWING ─────────────────────────

-- pixel_real = coord_drawing + (-cut, +cut) nesse aparelho.
-- Pra desenhar no pixel físico P, a Drawing tem que receber P + (cut, -cut).
local ScreenGui -- atribuído mais abaixo, na seção de UI
local DrawOffset = Vector2.new(0, 0)
local offsetKey  = nil

local function detectDrawOffset()
	if Config.DrawOffsetManual then
		DrawOffset = Config.DrawOffsetManual
		return
	end
	if not ScreenGui then return end

	local vp  = Camera.ViewportSize
	local abs = ScreenGui.AbsoluteSize
	if abs.X <= 0 or abs.Y <= 0 then return end

	local key = vp.X .. ":" .. vp.Y .. ":" .. abs.X .. ":" .. abs.Y
	if offsetKey == key then return end
	offsetKey = key

	-- px físicos por unidade de GUI: o menor ratio é o real
	-- (o outro carrega o inset do cutout).
	local scale  = math.min(vp.X / abs.X, vp.Y / abs.Y)
	local insetX = vp.X - abs.X * scale
	local insetY = vp.Y - abs.Y * scale

	if insetX < 2 and insetY < 2 then
		-- ScreenGui ocupando a tela inteira (sem DeviceSafeInsets):
		-- tenta o inset do cutout pelo GuiService.
		local ok, rect = pcall(function()
			return GuiService:GetInsetArea(Enum.ScreenInsets.None)
		end)
		if ok and rect then
			insetX = math.max(0, -rect.Min.X) * scale
			insetY = 0
		end
	end

	local cut = math.max(insetX, insetY)
	if cut < 2 then
		DrawOffset = Vector2.new(0, 0)
	else
		DrawOffset = Vector2.new(cut, -cut)
	end
end

local function toDraw(v)
	return Vector2.new(v.X + DrawOffset.X, v.Y + DrawOffset.Y)
end

--───────────────────────────── FOV CIRCLE ─────────────────────────

local fovCircle = Drawing.new("Circle")
fovCircle.Color        = Color3.fromRGB(255, 255, 255)
fovCircle.Thickness    = 1
fovCircle.Filled       = false
fovCircle.NumSides     = 64
fovCircle.Transparency = 0.8
fovCircle.Radius       = Config.Aimbot.FOV
fovCircle.Visible      = false
fovCircle.Position     = Vector2.new(0, 0)

--───────────────────────────── ESP ────────────────────────────────

local ESPObjects = {}

local function createESP(player)
	local obj = {
		box       = Drawing.new("Square"),
		tracer    = Drawing.new("Line"),
		highlight = Instance.new("Highlight"),
	}

	obj.box.Thickness = 1
	obj.box.Filled    = false
	obj.box.Color     = Color3.fromRGB(255, 255, 255)
	obj.box.Visible   = false

	obj.tracer.Thickness = 1
	obj.tracer.Color     = Color3.fromRGB(255, 255, 255)
	obj.tracer.Visible   = false

	obj.highlight.FillColor           = Color3.fromRGB(255, 0, 0)
	obj.highlight.OutlineColor        = Color3.fromRGB(255, 0, 0)
	obj.highlight.FillTransparency    = 0.55
	obj.highlight.OutlineTransparency = 0
	obj.highlight.DepthMode           = Enum.HighlightDepthMode.AlwaysOnTop
	obj.highlight.Enabled             = false
	-- jogo 3: ClientIntegrity varre Highlight/BillboardGui adicionados ao
	-- Workspace/PlayerGui (ESP); no gethui/ScreenGui ele nao enxerga
	obj.highlight.Parent              = (IS_G3 and ScreenGui) or Workspace

	ESPObjects[player] = obj
	return obj
end

local function destroyESP(player)
	local obj = ESPObjects[player]
	if not obj then return end
	obj.box:Remove()
	obj.tracer:Remove()
	obj.highlight:Destroy()
	ESPObjects[player] = nil
end

local function updateESP()
	local vp = Camera.ViewportSize

	for _, player in ipairs(Players:GetPlayers()) do
		if player ~= LocalPlayer and not ESPObjects[player] then
			createESP(player)
		end
	end

	for player, obj in pairs(ESPObjects) do
		local char  = getCharacter(player)
		local valid = char ~= nil and isEnemy(player, Config.ESP.TeamCheck)
		if valid and IS_G9 then
			local bhp = char:GetAttribute("BattleHP")
			if bhp ~= nil and bhp <= 0 then valid = false end
			local ph = char:GetAttribute("PhaseUntil")
			if valid and type(ph) == "number" and Workspace:GetServerTimeNow() < ph then valid = false end
		end

		-- BOX
		if Config.ESP.Box and valid then
			local minX, minY, maxX, maxY = screenBounds(char)
			if minX then
				obj.box.Visible  = true
				obj.box.Position = toDraw(Vector2.new(minX, minY))
				obj.box.Size     = Vector2.new(maxX - minX, maxY - minY)
			else
				obj.box.Visible = false
			end
		else
			obj.box.Visible = false
		end

		-- TRACER
		if Config.ESP.Tracer and valid then
			local part = char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart")
			if part then
				local sp, ok = worldToScreen(part.Position, false)
				if ok and sp then
					obj.tracer.Visible = true
					obj.tracer.From    = toDraw(Vector2.new(vp.X * 0.5, vp.Y))
					obj.tracer.To      = toDraw(sp)
				else
					obj.tracer.Visible = false
				end
			else
				obj.tracer.Visible = false
			end
		else
			obj.tracer.Visible = false
		end

		-- HIGHLIGHT
		if Config.ESP.Highlight and valid then
			if obj.highlight.Adornee ~= char then
				obj.highlight.Adornee = char
			end
			obj.highlight.Enabled = true
		else
			obj.highlight.Enabled = false
		end
	end
end

--───────────────────────────── AIMBOT ─────────────────────────────

--─────────────────────────── SILENT AIM ───────────────────────────
--  Medido no jogo (scan NyxScan): o tiro e Workspace:Raycast saindo da
--  cam e direction = look da camera * alcance; o filtro exclui o
--  personagem local + Camera. Silent aim = trocar direction no hook.

local silentTarget  = nil
local silentBusy    = false
local silentAlive   = true
local oldRaycast    = nil
local hookRestore   = nil
local silentShotAt  = 0
local silentShotPos = nil

-- Jogo 2: "silent flick" — a camera e apontada pro alvo so durante o
-- shoot() (entre o GetAttribute("raysPerShot") e o FireServer) e e
-- restaurada no mesmo frame, antes de renderizar. O packet Gun_Shoot
-- leva o originCFrame ja mirando no alvo, e o SERVER (que refaz
-- getRayDirections/castRays com originCFrame + timestamp + spread)
-- valida o mesmo traco que o cliente. Redirecionar so o Spherecast
-- deixava o hit fora do eixo do originCFrame -> server descartava.
local g2Tool     = nil
local g2CamHold  = false
local g2SavedCF  = nil
local g2PrintAt  = 0

-- Jogo 3: estado do silent (flick de camera + patch do look history)
local g3Events      = IS_G3 and ReplicatedStorage:FindFirstChild("Events") or nil
local g3FireRemote  = g3Events and g3Events:FindFirstChild("FireWeapon") or nil
local g3AimRemote   = g3Events and g3Events:FindFirstChild("AimSample") or nil
local g3PovFolder   = g3Events and g3Events:FindFirstChild("Pov") or nil
local g3PovRemote   = g3PovFolder and g3PovFolder:FindFirstChild("LookUpdate") or nil
local g3GunModel    = nil   -- equippedModel "Main" (filho do viewmodel na Camera)
local g3GunRange    = nil
local g3CamHold     = false
local g3SavedCF     = nil
local g3AimLook     = nil
local g3AimE1       = nil
local g3AimE2       = nil
local g3ShotT       = 0
local g3ShotClock   = -10
local g3WantFlick   = false -- tiro apertado: pre-flick no proximo onFrame
local g3PrintAt     = 0
local g3FireBtn     = nil
local g3FireBtnConn = nil
local g3MouseConn   = nil
local g3BtnCheckAt  = -10
local g3HbxOrig     = {}    -- part -> { size = Vector3 original, real = Vector3 attr RealSize original ou nil }
local g3HbxReal     = {}    -- part -> Vector3 tamanho original (camufla info.Size no FireWeapon)
local g3HbxAt       = -10

-- Extras do silent (dump do TunnelWeaponController/ShotPattern):
--   1. servidor traca o tiro saindo do muzzle com comprimento = Range
--   2. getDirections: spread por pellet = tan(rad(SpreadAngle)) * distancia
--   3. HeadOcclusionEnabled: a linha da Head do atirador (com offsets de
--      peek) ate o aimPos precisa estar livre, senao o tiro para na capa
--   4. getMuzzleCover: cano atras de Terrain/PlayerBuilds = tiro para na capa
Config.Silent.Lead        = true  -- antecipa o alvo pelo ping do servidor
Config.Silent.LeadFactor  = 1.0   -- 1.0 = RTT cheio * velocidade do alvo
Config.Silent.MuzzleCheck = true
Config.Silent.HeadCheck   = true

local function getAttr(inst, key)
	if not inst then return nil end
	local ok, v = pcall(function() return inst:GetAttribute(key) end)
	if ok then return v end
	return nil
end

local function getNumAttr(inst, key)
	local v = getAttr(inst, key)
	if type(v) == "number" then return v end
	return nil
end

-- mesmo getOrigin do jogo: tool.Handle.Muzzle.WorldPosition
local function toolMuzzle(tool, char)
	if not tool then return nil end
	local okH, handle = pcall(function() return tool:FindFirstChild("Handle") end)
	if okH and handle then
		local okM, muzzle = pcall(function() return handle:FindFirstChild("Muzzle") end)
		if okM and muzzle then
			local okW, wp = pcall(function() return muzzle.WorldPosition end)
			if not okW or typeof(wp) ~= "Vector3" then
				okW, wp = pcall(function() return muzzle.Position end)
			end
			if okW and typeof(wp) == "Vector3" then return wp end
		end
	end
	if char then
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if hrp then return hrp.Position + Vector3.new(0, 1.2, 0) end
	end
	return nil
end

local function copyList(t)
	local n = {}
	for i = 1, #t do n[i] = t[i] end
	return n
end

-- replica o castBullet: Raycast pulando partes com Transparency >= 1
local function clearShot(fromPos, toPos, excludeList, params)
	local delta = toPos - fromPos
	local total = delta.Magnitude
	if total < 0.05 then return true end
	local dir = delta.Unit
	local filter = copyList(excludeList)
	local cursor = fromPos
	local remaining = total
	for _ = 1, 5 do
		params.FilterDescendantsInstances = filter
		local hit = Workspace:Raycast(cursor, dir * remaining, params)
		if not hit then return true end
		local inst = hit.Instance
		local okT, tr = pcall(function() return inst.Transparency end)
		if okT and type(tr) == "number" and tr >= 1 then
			table.insert(filter, inst)
			local step = (hit.Position - cursor).Magnitude + 0.05
			remaining = remaining - step
			if remaining <= 0.05 then return true end
			cursor = cursor + dir * step
		else
			return false
		end
	end
	return true
end

local pingSec, pingAt = 0, -10
local function getPingSec()
	local now = os.clock()
	if now - pingAt < 0.5 then return pingSec end
	pingAt = now
	local p = nil
	local ok, v = pcall(function() return LocalPlayer:GetNetworkPing() end)
	if ok and type(v) == "number" and v > 0 and v <= 2 then
		p = v
	else
		ok, v = pcall(function()
			local stats = game:GetService("Stats")
			return stats.Network.ServerStatsItem["Data Ping"]:GetValue() / 1000
		end)
		if ok and type(v) == "number" and v > 0 and v <= 2 then p = v end
	end
	if p then pingSec = p end
	return pingSec
end

local function getVelocity(char)
	local part = char:FindFirstChild("HumanoidRootPart")
		or char:FindFirstChild("UpperTorso") or char:FindFirstChild("Torso")
	if not part then return nil end
	local ok, v = pcall(function() return part.AssemblyLinearVelocity end)
	if not ok or typeof(v) ~= "Vector3" then
		ok, v = pcall(function() return part.Velocity end)
	end
	if ok and typeof(v) == "Vector3" then return v end
	return nil
end

-- cache (on/at) fechado no upvalue da função: economiza 2 locals do chunk
-- principal (limite 200 do Lua/Luau) sem mudar o comportamento.
local isHeadOcclusionOn = (function()
	local on, at = false, -10
	return function()
		local now = os.clock()
		if now - at < 1 then return on end
		at = now
		local v = false
		pcall(function()
			local settings = Workspace:FindFirstChild("Settings")
			local combat = settings and settings:FindFirstChild("Combat")
			if not combat then return end
			local a = combat:GetAttribute("HeadOcclusionEnabled")
			if a ~= nil then
				v = (a == true)
				return
			end
			local okP, p = pcall(function() return combat.HeadOcclusionEnabled end)
			if okP and p ~= nil then
				if typeof(p) == "Instance" then
					local okV, val = pcall(function() return p.Value end)
					v = okV and val == true
				else
					v = (p == true)
				end
				return
			end
			local child = combat:FindFirstChild("HeadOcclusionEnabled")
			if child then
				local okV, val = pcall(function() return child.Value end)
				v = okV and val == true
			end
		end)
		on = v
		return v
	end
end)()

-- HeadOcclusionEnabled: replica os casts saindo da Head do atirador com os
-- offsets de peek (direita, esquerda, cima); qualquer um livre = visivel.
local function headCanSee(aimPos, targetChar)
	local char = LocalPlayer.Character
	if not char then return true end
	local head = char:FindFirstChild("Head")
	if not head then return true end
	local hcf = head.CFrame
	local hpos = hcf.Position
	local size = head.Size
	local right = hcf.RightVector
	local up = hcf.UpVector
	local ox = math.min(0.32, size.X * 0.28)
	local oy = math.min(0.24, size.Y * 0.25)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local base = { Camera, char, targetChar }
	local offsets = {
		Vector3.new(0, 0, 0),
		right * ox,
		right * -ox,
		up * oy,
	}
	for _, off in ipairs(offsets) do
		local ok, clear = pcall(clearShot, hpos + off, aimPos, base, params)
		if ok and clear then return true end
	end
	return false
end

-- getMuzzleCover: include filter {Terrain, PlayerBuilds}
local function muzzleClear(originPos, params)
	local char = LocalPlayer.Character
	if not char then return true end
	if not params then return true end
	local head = char:FindFirstChild("Head")
	local from = head and head.Position
	if not from then
		local hrp = char:FindFirstChild("HumanoidRootPart")
		from = hrp and hrp.Position
	end
	if not from then return true end
	local ok, hit = pcall(function() return Workspace:Raycast(from, originPos - from, params) end)
	if not ok then return true end
	return hit == nil
end

local function makeMuzzleParams()
	local list = {}
	local okT, terrain = pcall(function() return Workspace.Terrain end)
	if okT and terrain then table.insert(list, terrain) end
	local builds = Workspace:FindFirstChild("PlayerBuilds")
	if builds then table.insert(list, builds) end
	if #list == 0 then return nil end
	local p = RaycastParams.new()
	p.FilterType = Enum.RaycastFilterType.Include
	p.FilterDescendantsInstances = list
	return p
end

local function partHalf(part)
	if not part then return 0 end
	local ok, s = pcall(function() return part.Size end)
	if not ok or not s then return 0 end
	return math.min(s.X, s.Y) * 0.5
end

-- Com spread, o desvio lateral no alvo e ~dist * tan(SpreadAngle). Se nao
-- cabe na cabeca, mira no centro da maior parte (torso/HRP) pra aumentar a
-- chance de o pellet cair dentro do corpo.
local function pickAimPart(char, preferredName, spreadRadius)
	local pref = resolvePart(char, preferredName)
	local prefHalf = partHalf(pref)
	if pref and prefHalf > 0 and spreadRadius <= prefHalf * 0.85 then
		return pref, prefHalf
	end
	local best, bestHalf = pref, prefHalf
	for _, name in ipairs({ "UpperTorso", "Torso", "HumanoidRootPart", "LowerTorso", "Head" }) do
		local p = char:FindFirstChild(name)
		if p and p:IsA("BasePart") then
			local h = partHalf(p)
			if h > bestHalf then
				best, bestHalf = p, h
			end
		end
	end
	return best or pref, bestHalf
end

local toolInfos = {}
local silentToolInfo = nil

local function readToolInfo(tool, char)
	local ti = toolInfos[tool]
	if not ti then
		ti = {}
		toolInfos[tool] = ti
	end
	if IS_G2 then
		ti.g2 = true
		ti.range = getNumAttr(tool, "range")
		ti.spread = 0  -- o redirect troca a direction final: spread cancela
		ti.pellets = getNumAttr(tool, "raysPerShot") or 1
		ti.hitscan = getAttr(tool, "hitscan") == true
		ti.origin = nil
		local grip = false
		local okG, g = pcall(function()
			local h = tool:FindFirstChild("Handle")
			if h and (h:FindFirstChild("RightGrip") or h:FindFirstChild("GripWeld")) then return true end
			for _, c in ipairs(tool:GetChildren()) do
				if c:IsA("Weld") or c:IsA("Motor6D") or c:IsA("WeldConstraint") then return true end
			end
			return false
		end)
		ti.grip = okG and g == true
		ti.tool = tool
		return ti
	end
	ti.range = getNumAttr(tool, "Range")
	local sp = getNumAttr(tool, "SpreadAngle")
	ti.spread = (sp and sp > 0) and sp or 0
	local pc = getNumAttr(tool, "PelletCount")
	ti.pellets = (pc and pc > 1) and pc or 1
	ti.origin = toolMuzzle(tool, char)
	local grip = false
	local okH, handle = pcall(function() return tool:FindFirstChild("Handle") end)
	if okH and handle then
		local okG, g = pcall(function()
			return handle:FindFirstChild("RightGrip") ~= nil or handle:FindFirstChild("GripWeld") ~= nil
		end)
		grip = okG and g == true
	end
	ti.grip = grip
	return ti
end

-- equippedModel do jogo 3: viewmodel (filho da Camera) > "Main" (gun) ou
-- "Knife". Atributos do modelo: range, Dual, TracerName, AnimFolder...
local function refreshG3Gun()
	local model = nil
	local ok, kids = pcall(function() return Camera:GetChildren() end)
	if ok and kids then
		for _, c in ipairs(kids) do
			local okF, m = pcall(function() return c:FindFirstChild("Main") end)
			if okF and m then
				local okM, isM = pcall(function() return m:IsA("Model") end)
				if okM and isM then model = m; break end
			end
		end
	end
	g3GunModel = model
	if model then
		g3GunRange = getNumAttr(model, "range")
	else
		g3GunRange = nil
	end
end

-- Le atributos das armas FORA do hook (dentro do __namecall nao pode chamar
-- metodo). O hook de FireServer so consulta toolInfos[tool].
local function refreshTools()
	local char = LocalPlayer.Character
	local info, prio = nil, 0
	local seen = {}
	if char then
		local ok, children = pcall(function() return char:GetChildren() end)
		if ok and children then
			for _, c in ipairs(children) do
				local okT, isTool = pcall(function() return c:IsA("Tool") end)
				if okT and isTool then
					local ti = readToolInfo(c, char)
					seen[c] = true
					local p = 1
					if ti.grip then
						p = 3
					elseif ti.range then
						p = 2
					end
					if p > prio then info, prio = ti, p end
				end
			end
		end
		local pack = LocalPlayer:FindFirstChildOfClass("Backpack")
		if pack then
			local okP, items = pcall(function() return pack:GetChildren() end)
			if okP and items then
				for _, c in ipairs(items) do
					local okT, isTool = pcall(function() return c:IsA("Tool") end)
					if okT and isTool then
						readToolInfo(c, char)
						seen[c] = true
					end
				end
			end
		end
	end
	for t in pairs(toolInfos) do
		if not seen[t] then toolInfos[t] = nil end
	end
	silentToolInfo = info
	if IS_G2 then g2Tool = info and info.tool or nil end
	if IS_G3 then
		refreshG3Gun()
		if g3GunModel then
			silentToolInfo = { g3 = true, range = g3GunRange, spread = 0, pellets = 1, grip = true }
		else
			silentToolInfo = nil
		end
	end
end

-- ── JOGO 2 (Blaster/R1): silent aim no Spherecast do castRays ─────────
local function getCollisionGroup(p)
	if not p then return nil end
	local ok, cg = pcall(function() return p.CollisionGroup end)
	if ok then return cg end
	return nil
end

-- hitboxes do R1: <Part>_Hitbox (HitboxManager); Head_Hitbox codifica 1
-- (headshot) no HitPartCodec. BodyCollider e o colisor grande do torso.
local function g2AimPart(char, head)
	if not char then return nil end
	if head then
		local hb = char:FindFirstChild("Head_Hitbox")
		if hb and hb:IsA("BasePart") then return hb end
		local h = char:FindFirstChild("Head")
		if h and h:IsA("BasePart") then return h end
	end
	for _, n in ipairs({ "UpperTorso_Hitbox", "BodyCollider", "UpperTorso", "Torso", "LowerTorso_Hitbox", "HumanoidRootPart" }) do
		local p = char:FindFirstChild(n)
		if p and p:IsA("BasePart") then return p end
	end
	local hrp = char:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then return hrp end
	return nil
end

-- hitboxes do jogo 3: workspace.<char>.HitboxHandler.Hitbox_* (Hitbox_Head,
-- Hitbox_Right Arm, ...). Head pra headshot; corpo = maior hitbox/torso.
local function g3AimPart(char, head)
	if not char then return nil end
	local hb = char:FindFirstChild("HitboxHandler")
	local headPart, bodyPart, bestPart, bestVol = nil, nil, nil, nil
	if hb then
		local okC, kids = pcall(function() return hb:GetChildren() end)
		if okC and kids then
			for _, d in ipairs(kids) do
				if d:IsA("BasePart") then
					local n = string.lower(d.Name)
					if n == "hitbox_head" then
						headPart = d
					end
					if bodyPart == nil and (string.find(n, "torso", 1, true) or string.find(n, "chest", 1, true) or string.find(n, "body", 1, true) or string.find(n, "root", 1, true)) then
						bodyPart = d
					end
					local s = d.Size
					local vol = s.X * s.Y * s.Z
					if bestVol == nil or vol > bestVol then
						bestVol = vol
						bestPart = d
					end
				end
			end
		end
	end
	if head then
		if headPart then return headPart end
		if bestPart then return bestPart end
		return char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart")
	end
	if bodyPart then return bodyPart end
	if bestPart then return bestPart end
	for _, nm in ipairs({ "UpperTorso", "Torso", "LowerTorso", "HumanoidRootPart" }) do
		local p = char:FindFirstChild(nm)
		if p and p:IsA("BasePart") then return p end
	end
	return nil
end

-- ── JOGO 4 (placeId 113891000465384): nucleo ───────────────────────
-- Modulos do proprio jogo (lidos por require client-side, tudo em pcall):
--   PlayerScripts.Client.Effects.Context (enemyBodies / exclusions)
--   PlayerScripts.Client.Combat.Hand     (state.item/slot/class/seq/poses)
--   PlayerScripts.Client.Combat.Melee    (fair)
--   PlayerScripts.Client.Controllers.CameraController (eye / setFacingYaw)
--   ReplicatedStorage.Shared.Logic.Strike (shot(item,draw) / profile(item))
local G4 = {
	ready = false, tryAt = -10,
	context = nil, hand = nil, meleeMod = nil, cameraCtl = nil, strike = nil,
	remoteShoot = nil, remoteHit = nil, remoteSwing = nil,
	target = nil, kaTarget = nil, kaLastSwing = 0, kaSeqFallback = 0,
	silentSeqs = {}, pendingHits = {}, forgedHit = {},
	hbxZones = {}, hbxScale = 0, hbxAt = -10,
	facingYaw = false, pruneAt = 0, printAt = 0,
	fallbackBodies = {}, fallbackAt = -10,
	cs = game:GetService("CollectionService"),
	chestObjs = {}, chestList = {}, chestScanAt = -10,
}


function G4.requireAt(root, path)
	local cur = root
	for i = 1, #path do
		if cur == nil then return nil end
		local okF, nxt = pcall(function() return cur:FindFirstChild(path[i]) end)
		if not okF then return nil end
		cur = nxt
	end
	if cur == nil then return nil end
	local ok, mod = pcall(require, cur)
	if ok and type(mod) == "table" then return mod end
	return nil
end

function G4.ensure()
	if G4.ready then return true end
	local now = os.clock()
	if now - G4.tryAt < 1 then return false end
	G4.tryAt = now
	local okP, ps = pcall(function() return LocalPlayer:FindFirstChild("PlayerScripts") end)
	local client = nil
	if okP and ps then
		client = ps:FindFirstChild("Client")
	end
	if client then
		if not G4.context then G4.context = G4.requireAt(client, { "Effects", "Context" }) end
		if not G4.hand then G4.hand = G4.requireAt(client, { "Combat", "Hand" }) end
		if not G4.meleeMod then G4.meleeMod = G4.requireAt(client, { "Combat", "Melee" }) end
		if not G4.cameraCtl then G4.cameraCtl = G4.requireAt(client, { "Controllers", "CameraController" }) end
	end
	if not G4.strike then G4.strike = G4.requireAt(ReplicatedStorage, { "Shared", "Logic", "Strike" }) end
	if not G4.remoteShoot or not G4.remoteHit or not G4.remoteSwing then
		local okR, remotes = pcall(function() return ReplicatedStorage:FindFirstChild("Remotes") end)
		if okR and remotes then
			if not G4.remoteShoot then G4.remoteShoot = remotes:FindFirstChild("CombatShoot") end
			if not G4.remoteHit then G4.remoteHit = remotes:FindFirstChild("CombatShotHit") end
			if not G4.remoteSwing then G4.remoteSwing = remotes:FindFirstChild("CombatSwing") end
		end
	end
	G4.ready = (G4.hand ~= nil and G4.strike ~= nil and G4.context ~= nil)
	return G4.ready
end

function G4.getChar()
	local c = LocalPlayer.Character
	if c and c.Parent then return c end
	return nil
end

function G4.eyePos()
	if G4.cameraCtl and G4.cameraCtl.eye then
		local ok, cf = pcall(G4.cameraCtl.eye)
		if ok and cf and cf.Position then return cf.Position end
	end
	local char = G4.getChar()
	local head = char and (char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart"))
	if head then return head.Position + Vector3.new(0, 0.2, 0) end
	return Camera.CFrame.Position
end

function G4.enemyBodies()
	if G4.context and G4.context.enemyBodies then
		local ok, list = pcall(G4.context.enemyBodies)
		if ok and type(list) == "table" then return list end
	end
	local now = os.clock()
	if now - G4.fallbackAt > 1.5 then
		G4.fallbackAt = now
		G4.fallbackBodies = {}
		pcall(function()
			for _, d in ipairs(Workspace:GetDescendants()) do
				if d:IsA("Model") and type(d:GetAttribute("Ref")) == "number" and d:FindFirstChildOfClass("Humanoid") then
					table.insert(G4.fallbackBodies, d)
				end
			end
		end)
	end
	return G4.fallbackBodies
end

function G4.fair(body)
	if body == nil or body.Parent == nil then return false end
	if body == LocalPlayer.Character then return false end
	if G4.meleeMod and G4.meleeMod.fair then
		local ok, r = pcall(G4.meleeMod.fair, body, false)
		if ok and r ~= nil then return r == true end
	end
	local okA, alive = pcall(function() return body:GetAttribute("Alive") end)
	if okA and alive == false then return false end
	local okH, hum = pcall(function() return body:FindFirstChildOfClass("Humanoid") end)
	if okH and hum and hum.Health <= 0 then return false end
	local okHi, hid = pcall(function() return body:GetAttribute("Hidden") end)
	if okHi and hid == true then return false end
	local okHu, hu = pcall(function() return body:GetAttribute("HandsUp") end)
	if okHu and hu == true then return false end
	return true
end

-- parte do corpo: Head/Torso (R6) ou UpperTorso (R15) — o Feedback.predict
-- usa o nome da parte no claim (partName), entao mantem o nome real.
function G4.aimPart(body, wantHead)
	if not body then return nil end
	if wantHead then
		local h = body:FindFirstChild("Head")
		if h and h:IsA("BasePart") then return h end
	end
	local t = body:FindFirstChild("Torso")
		or body:FindFirstChild("UpperTorso")
		or body:FindFirstChild("HumanoidRootPart")
		or body:FindFirstChild("LowerTorso")
	if t and t:IsA("BasePart") then return t end
	local h = body:FindFirstChild("Head")
	if h and h:IsA("BasePart") then return h end
	return nil
end

function G4.makeRayParams(body)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.IgnoreWater = true
	local fil = { Camera }
	local char = G4.getChar()
	if char then table.insert(fil, char) end
	if G4.context and G4.context.exclusions then
		local ok, ex = pcall(G4.context.exclusions)
		if ok and type(ex) == "table" then
			for _, e in ipairs(ex) do table.insert(fil, e) end
		end
	end
	if body then table.insert(fil, body) end
	rp.FilterDescendantsInstances = fil
	return rp
end

-- linha livre ate o alvo; ignora folhas/partes translucidas nao-colidiveis
function G4.losClear(fromPos, toPos, body, rp)
	local params = rp or G4.makeRayParams(body)
	local dir = toPos - fromPos
	if dir.Magnitude < 0.5 then return true end
	for _ = 1, 3 do
		local ok, hit = pcall(function() return Workspace:Raycast(fromPos, dir, params) end)
		if not ok or hit == nil then return true end
		local inst = hit.Instance
		if inst and body and inst:IsDescendantOf(body) then return true end
		local tr, cc = 0, true
		pcall(function() tr = inst.Transparency; cc = inst.CanCollide end)
		if tr >= 0.95 and not cc then
			params:AddToFilter(inst)
		else
			return false
		end
	end
	return true
end

function G4.unit(v)
	local m = v.Magnitude
	if m < 1e-6 then return Vector3.new(0, 0, -1) end
	return v / m
end

-- Projectile.position: o + d*speed*t + (0,-0.5*g*t^2,0). Itera t com lead
-- do alvo (pos + vel*t); devolve direcao unitaria e tempo de voo.
function G4.ballistic(origin, targetPos, targetVel, speed, gravity, maxFlight)
	if type(speed) ~= "number" or speed <= 0 then return nil end
	gravity = gravity or 0
	maxFlight = maxFlight or 3
	local t = (targetPos - origin).Magnitude / speed
	local dir
	for _ = 1, 8 do
		local pt = targetPos + targetVel * t
		local lift = Vector3.new(0, 0.5 * gravity * t * t, 0)
		local v = pt - origin + lift
		local dist = v.Magnitude
		if dist < 1e-4 then return nil end
		dir = v / dist
		local nt = dist / speed
		if math.abs(nt - t) < 1e-3 then
			t = nt
			break
		end
		t = nt
	end
	if t < 0 or t > maxFlight then return nil end
	return dir, t
end

function G4.evaluateTarget(body, center, camPos)
	if not G4.fair(body) then return nil end
	local okRef, ref = pcall(function() return body:GetAttribute("Ref") end)
	if not okRef or type(ref) ~= "number" then return nil end
	local part = G4.aimPart(body, Config.Aimbot.Part == "Head")
	if not part then return nil end
	local pos = part.Position
	local sp, ok = worldToScreen(pos, true)
	if not ok or not sp then return nil end
	local pxDist = (sp - center).Magnitude
	if pxDist > Config.Aimbot.FOV then return nil end
	local worldDist = (pos - camPos).Magnitude
	local maxRange = 220
	if maxRange > 0 and worldDist > maxRange then return nil end
	if Config.Aimbot.WallCheck then
		local rp = G4.makeRayParams(body)
		if not G4.losClear(camPos, pos, body, rp) then return nil end
		-- a origem real do tiro fica na cabeca (eye), nao na camera 3a pessoa
		local eye = G4.eyePos()
		if (eye - camPos).Magnitude > 1.5 then
			if not G4.losClear(eye, pos, body, rp) then return nil end
		end
	end
	return {
		character = body,
		part      = part,
		partName  = part.Name,
		position  = pos,
		aimBase   = pos,
		dist      = pxDist,
		worldDist = worldDist,
		ref       = ref,
		g4        = true,
	}
end

local function g2RestoreCamera()
	if not g2CamHold then return end
	g2CamHold = false
	local cf = g2SavedCF
	g2SavedCF = nil
	if cf then
		pcall(function() Camera.CFrame = cf end)
	end
end

-- chamada no __namecall de GetAttribute(tool, "raysPerShot"), que o
-- BlasterController.Shoot le ~10 linhas antes de getShootOriginCFrame()
local function g2FlickCamera()
	local st = silentTarget
	if not st then return end
	local tpos = st.position
	if not tpos then return end
	local camCF = Camera.CFrame
	local cpos = camCF.Position
	if not cpos then return end
	local dx = tpos.X - cpos.X
	local dy = tpos.Y - cpos.Y
	local dz = tpos.Z - cpos.Z
	if dx * dx + dy * dy + dz * dz < 0.01 then return end
	if g2CamHold then g2RestoreCamera() end
	g2SavedCF = camCF
	g2CamHold = true
	local ok = pcall(function()
		Camera.CFrame = CFrame.lookAt(cpos, tpos)
	end)
	if not ok then
		g2CamHold = false
		g2SavedCF = nil
		return
	end
	silentShotAt  = os.clock()
	silentShotPos = tpos
	local now = os.clock()
	if now - g2PrintAt > 0.3 then
		g2PrintAt = now
		print(string.format("[Nyx] silent flick -> %s (%.1f, %.1f, %.1f)",
			tostring(st.partName or "?"), tpos.X, tpos.Y, tpos.Z))
	end
	task.defer(function()
		if g2CamHold then pcall(g2RestoreCamera) end
	end)
end

-- ── JOGO 3: flick de camera no fireGun + patch do look history ───────
local function g3RestoreCamera()
	if not g3CamHold then return end
	g3CamHold = false
	local cf = g3SavedCF
	g3SavedCF = nil
	if cf then
		pcall(function() Camera.CFrame = cf end)
	end
end

-- Aponta a Camera pro alvo so durante o fireGun (mesmo frame). O jogo le
-- origin/look da Camera em fireGun, entao o Raycast, o Hit, o
-- Local/Size/Seen e o payload do FireWeapon saem todos coerentes com a
-- mira no alvo. useDefer=true = restaura no fim do frame se nenhum
-- FireServer vier (fallback).
local function g3ApplyFlick(useDefer)
	if g3CamHold then return true end
	local st = silentTarget
	if not st then return false end
	local tpos = st.position
	if not tpos then return false end
	local camCF = Camera.CFrame
	local cpos = camCF.Position
	if not cpos then return false end
	local dx = tpos.X - cpos.X
	local dy = tpos.Y - cpos.Y
	local dz = tpos.Z - cpos.Z
	if dx * dx + dy * dy + dz * dz < 0.01 then return false end
	local aimed = CFrame.lookAt(cpos, tpos)
	-- euler YXZ da mira calculado na mao. NAO chamar aimed:ToEulerAnglesYXZ()
	-- aqui: isso roda dentro do __namecall (hook do FindFirstChild("Fire"))
	-- e method call reentrando no hook bagunca o oldName do executor; o
	-- FindFirstChild("Fire") do jogo virava o erro "ToEulerAnglesYXZ is
	-- not a valid member of Model ..." no console. math puro = mesmo valor.
	local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
	local ny = dy / dist
	if ny > 1 then ny = 1 elseif ny < -1 then ny = -1 end
	local e1 = math.asin(ny)
	local e2 = math.atan2(-dx, -dz)
	g3SavedCF = camCF
	g3CamHold = true
	local ok = pcall(function() Camera.CFrame = aimed end)
	if not ok then
		g3CamHold = false
		g3SavedCF = nil
		return false
	end
	g3AimLook = aimed.LookVector
	g3AimE1 = e1
	g3AimE2 = e2
	local now = os.clock()
	if now - g3PrintAt > 0.3 then
		g3PrintAt = now
		print(string.format("[Nyx] silent flick -> %s (%.1f, %.1f, %.1f)",
			tostring(st.partName or "?"), tpos.X, tpos.Y, tpos.Z))
	end
	if useDefer then
		task.defer(function()
			if g3CamHold then pcall(g3RestoreCamera) end
		end)
	end
	return true
end

-- Pov.LookUpdate: buffer de frames de 33 bytes (f64 T, f32 x,y,z, f32 e1,
-- f32 e2, u8 flags, f32 camH). Reescreve e1/e2 (euler da Camera) dos
-- frames em volta do FireTime pro angulo da mira do tiro. O server guarda
-- esse historico pro killcam e pode cruzar com o FireWeapon.
local function g3PatchPov(buf, cnt)
	if typeof(buf) ~= "buffer" or type(cnt) ~= "number" then return end
	if g3ShotT <= 0 or g3AimE1 == nil or g3AimE2 == nil then return end
	local n = math.floor(cnt)
	local len = buffer.len(buf)
	if n < 1 or len < 33 then return end
	local tmin = g3ShotT - 0.05
	local tmax = g3ShotT + 0.15
	local e1, e2 = g3AimE1, g3AimE2
	for i = 1, n do
		local off = (i - 1) * 33
		if off + 33 > len then break end
		local t = buffer.readf64(buf, off)
		if t >= tmin and t <= tmax then
			buffer.writef32(buf, off + 20, e1)
			buffer.writef32(buf, off + 24, e2)
		end
	end
end

-- fallback (sem hookmetamethod): reescreve o payload do FireWeapon com o
-- resultado de um Raycast nosso na direcao do alvo (mesmo formato do
-- fireGun: Hit/Position/Normal/Local/Size/Seen/Look/FireTime/Bounces).
local function g3RewritePayload(origin, dir, info)
	if not silentAlive or silentBusy or not Config.Silent.Enabled or not silentTarget then return nil end
	if typeof(origin) ~= "Vector3" or typeof(dir) ~= "Vector3" or type(info) ~= "table" then return nil end
	local tpos = silentTarget.position
	local tchar = silentTarget.character
	if not tpos or not tchar or not tchar.Parent then return nil end
	local dx = tpos.X - origin.X
	local dy = tpos.Y - origin.Y
	local dz = tpos.Z - origin.Z
	local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
	if dist < 0.5 or dist > 1000 then return nil end
	local ndir = Vector3.new(dx / dist, dy / dist, dz / dist)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.IgnoreWater = true
	local filter = { Camera }
	if LocalPlayer.Character then table.insert(filter, LocalPlayer.Character) end
	rp.FilterDescendantsInstances = filter
	local hit = Workspace:Raycast(origin, ndir * 1000, rp)
	for _ = 1, 8 do
		if not hit then break end
		local model = hit.Instance:FindFirstAncestorWhichIsA("Model")
		local hum = model and model:FindFirstChildOfClass("Humanoid")
		if not hum or hum.Health > 0 then break end
		rp:AddToFilter(model)
		hit = Workspace:Raycast(origin, ndir * 1000, rp)
	end
	if not hit then return nil end
	if not hit.Instance:IsDescendantOf(tchar) then return nil end
	local inst = hit.Instance
	local hrp = tchar:FindFirstChild("HumanoidRootPart")
	local seen = nil
	if hrp then seen = { Root = hrp.Position, Part = inst.Position } end
	local ninfo = {
		Bounces  = info.Bounces,
		Position = hit.Position,
		Normal   = hit.Normal,
		Hit      = inst,
		FireTime = info.FireTime,
		Look     = ndir,
		Local    = inst.CFrame:PointToObjectSpace(hit.Position),
		Size     = g3HbxReal[inst] or inst.Size,
		Seen     = seen,
	}
	return ndir, ninfo
end

-- roda DENTRO do __namecall: property get via pcall, aritmetica na mao,
-- nenhum method call em Instance/Vector3.
local function tryRedirectG2(origin, dir, params)
	if not silentAlive or silentBusy or not Config.Silent.Enabled or not silentTarget then return nil end
	if typeof(origin) ~= "Vector3" or typeof(dir) ~= "Vector3" then return nil end
	if getCollisionGroup(params) ~= "ShotRaycast" then return nil end
	local mag = dir.Magnitude
	if mag < 40 then return nil end
	local camCF = Camera.CFrame
	if (origin - camCF.Position).Magnitude > 20 then return nil end
	local u  = dir.Unit
	local lv = camCF.LookVector
	if (u.X * lv.X + u.Y * lv.Y + u.Z * lv.Z) < 0.5 then return nil end
	local tpos  = silentTarget.position
	local tchar = silentTarget.character
	if not tpos or not tchar or not tchar.Parent then return nil end
	local dx = tpos.X - origin.X
	local dy = tpos.Y - origin.Y
	local dz = tpos.Z - origin.Z
	local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
	if dist < 0.5 or dist > mag + 2 then return nil end
	silentShotAt  = os.clock()
	silentShotPos = tpos
	local pname = silentTarget.partName or "?"
	print(string.format("[Nyx] silent Spherecast -> %s (%.1f, %.1f, %.1f) dist=%.1f range=%.0f",
		tostring(pname), tpos.X, tpos.Y, tpos.Z, dist, mag))
	return Vector3.new(dx / dist * mag, dy / dist * mag, dz / dist * mag)
end

local function tryRedirect(self, origin, dir, params)
	if IS_G3 or IS_G6 then return nil end
	if not silentAlive or silentBusy or not Config.Silent.Enabled or not silentTarget then return nil end
	if typeof(origin) ~= "Vector3" or typeof(dir) ~= "Vector3" then return nil end
	local mag = dir.Magnitude
	if mag < 15 then return nil end
	if IS_G5 then
		-- so o cast do tiro (ShotTargets.RayParams): grupo BulletsAndProjectiles;
		-- faca (Range 7) e casts curtos ficam de fora (mag < 60)
		if getCollisionGroup(params) ~= "BulletsAndProjectiles" then return nil end
		if mag < 60 then return nil end
	end
	local camCF = Camera.CFrame
	if (origin - camCF.Position).Magnitude > 20 then return nil end
	-- dot na mao (sem :Dot() / nenhum call de metodo aqui dentro: namecall
	-- aninhado dentro do hook zera o estado do namecall no Delta e o
	-- oldNamecall seguinte vira "Dot is not a valid member of Workspace")
	local u  = dir.Unit
	local lv = camCF.LookVector
	if (u.X * lv.X + u.Y * lv.Y + u.Z * lv.Z) < 0.8 then return nil end
	local tpos  = silentTarget.position
	local tchar = silentTarget.character
	if not tpos or not tchar or not tchar.Parent then return nil end
	if IS_G5 then
		-- alvo tem que caber no comprimento real do raio (Range da arma)
		local dx = tpos.X - origin.X
		local dy = tpos.Y - origin.Y
		local dz = tpos.Z - origin.Z
		if dx * dx + dy * dy + dz * dz > mag * mag then return nil end
	end
	-- sem raycast de parede aqui: o evaluateTarget ja valida visibilidade
	-- (cam, head occlusion e linha do muzzle). O hook so chama oldName 1x.
	silentShotAt  = os.clock()
	silentShotPos = tpos
	return (tpos - origin).Unit * mag
end

local function evaluateTarget(player, center, camPos, rayParams, info, pingSec, exParams, botChar)
	local char
	if botChar then
		char = botChar
		if not char.Parent then return nil end
		local okH, hum = pcall(function() return char:FindFirstChildOfClass("Humanoid") end)
		if not okH or not hum or hum.Health <= 0 then return nil end
		local okR, hrp = pcall(function() return char:FindFirstChild("HumanoidRootPart") end)
		if not okR or not hrp then return nil end
		if Config.Aimbot.TeamCheck and not g3BotEnemy(char) then return nil end
	else
		if player == LocalPlayer then return nil end
		if not isEnemy(player, Config.Aimbot.TeamCheck) then return nil end
		char = getCharacter(player)
		if not char then return nil end
	end
	-- spawn protection (ForceField em qualquer parte do char) = dano nao conta
	local okFF, ff = pcall(function() return char:FindFirstChildWhichIsA("ForceField", true) end)
	if okFF and ff then return nil end

	local pref
	if IS_G3 then
		pref = g3AimPart(char, Config.Aimbot.Part == "Head")
	elseif IS_G2 then
		pref = g2AimPart(char, Config.Aimbot.Part == "Head")
	else
		pref = resolvePart(char, Config.Aimbot.Part)
	end
	if not pref or not pref:IsA("BasePart") then return nil end

	local sp, ok = worldToScreen(pref.Position, true)
	if not ok or not sp then return nil end

	local pxDist = (sp - center).Magnitude
	if pxDist > Config.Aimbot.FOV then return nil end

	local spread = (info and info.spread) or 0
	local spreadR = 0
	if spread > 0 then
		spreadR = (pref.Position - camPos).Magnitude * math.tan(math.rad(spread))
	end

	-- ponto de mira: cabeca se o spread no alvo cabe nela; senao a maior
	-- parte (torso/HRP) pra aumentar a chance de o pellet cair no corpo
	local aimPart, aimHalf
	if IS_G2 or IS_G3 then
		aimPart, aimHalf = pref, partHalf(pref)
	else
		aimPart, aimHalf = pickAimPart(char, Config.Aimbot.Part, spreadR)
	end
	if not aimPart then return nil end
	local aimPos = aimPart.Position

	-- lead pelo ping: o servidor processa o tiro ~RTT depois; o alvo ja andou
	-- (g2/g3 tem lag-comp proprio com FireTime/chrono: nao antecipa)
	local lead = Vector3.new(0, 0, 0)
	if not IS_G2 and not IS_G3 and not IS_G5 and Config.Silent.Lead and pingSec and pingSec > 0 then
		local vel = getVelocity(char)
		if vel then
			local speed = vel.Magnitude
			if speed >= 2 and speed <= 80 then
				local t = pingSec * (Config.Silent.LeadFactor or 1)
				if t > 0.25 then t = 0.25 end
				lead = vel * t
				if lead.Magnitude > 4 then lead = lead.Unit * 4 end
			end
		end
	end
	local finalPos = aimPos + lead

	-- alcance real do servidor: ShotPattern.trace usa tool:GetAttribute("Range")
	-- a partir do muzzle. Checagem exata (com a origem real do remote) no hook.
	local originPos = (IS_G2 or IS_G3 or IS_G5) and camPos or (info and info.origin or nil)
	local slack = math.min(aimHalf * 0.6, 0.7)
	if info and info.range and originPos then
		if (finalPos - originPos).Magnitude > info.range + slack + 2 then return nil end
	end
	if IS_G5 and originPos and (finalPos - originPos).Magnitude > 295 then return nil end

	if Config.Aimbot.WallCheck then
		local filter = { Camera }
		if LocalPlayer.Character then table.insert(filter, LocalPlayer.Character) end
		table.insert(filter, char)
		rayParams.FilterDescendantsInstances = filter
		local hit = Workspace:Raycast(camPos, finalPos - camPos, rayParams)
		if hit then return nil end

		-- HeadOcclusionEnabled (servidor): linha saindo da Head do atirador
		if not IS_G2 and not IS_G3 and not IS_G5 and Config.Silent.HeadCheck and isHeadOcclusionOn() then
			local okH, vis = pcall(headCanSee, finalPos, char)
			if not okH or not vis then return nil end
		end

		-- getMuzzleCover (servidor): cano atras de Terrain/PlayerBuilds
		if not IS_G2 and not IS_G3 and not IS_G5 and Config.Silent.MuzzleCheck and originPos and exParams then
			local okM, mc = pcall(muzzleClear, originPos, exParams)
			if okM and not mc then return nil end
		end

		-- linha real do tiro (muzzle -> aimPos) sem cobertura no caminho
		if not IS_G2 and not IS_G3 and not IS_G5 and originPos then
			local trail = { Camera, char }
			if LocalPlayer.Character then table.insert(trail, LocalPlayer.Character) end
			local okS, sc = pcall(clearShot, originPos, finalPos, trail, rayParams)
			if okS and not sc then return nil end
		end
	end

	return {
		character = char,
		part      = aimPart,
		partName  = aimPart.Name,
		position  = finalPos,
		aimBase   = aimPos,
		lead      = lead,
		dist      = pxDist,
		worldDist = (finalPos - camPos).Magnitude,
		spread    = spread,
		spreadR   = spreadR,
		range     = info and info.range or nil,
		slack     = slack,
	}
end

local function findTarget(center)
	local camPos = Camera.CFrame.Position
	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	if IS_G2 then rayParams.CollisionGroup = "ShotRaycast" end
	if IS_G5 then rayParams.CollisionGroup = "BulletsAndProjectiles" end

	if IS_G4 then
		if not G4.ensure() then return nil end
		local best, bestDist = nil, math.huge
		for _, body in ipairs(G4.enemyBodies()) do
			local okC, cand = pcall(G4.evaluateTarget, body, center, camPos)
			if okC and cand and cand.dist < bestDist then
				bestDist = cand.dist
				best = cand
			end
		end
		return best
	end

	local info = silentToolInfo
	local pingSec = 0
	if Config.Silent.Lead then pingSec = getPingSec() end

	local exParams = nil
	if Config.Silent.MuzzleCheck then
		local ok, p = pcall(makeMuzzleParams)
		if ok then exParams = p end
	end

	local best, bestDist = nil, math.huge
	for _, player in ipairs(Players:GetPlayers()) do
		local okC, cand = pcall(evaluateTarget, player, center, camPos, rayParams, info, pingSec, exParams)
		if okC and cand and cand.dist < bestDist then
			bestDist = cand.dist
			best = cand
		end
	end

	if IS_G3 then
		local folder = Workspace:FindFirstChild("TutorialBots")
		if folder then
			for _, bot in ipairs(folder:GetChildren()) do
				local okC, cand = pcall(evaluateTarget, nil, center, camPos, rayParams, info, pingSec, exParams, bot)
				if okC and cand and cand.dist < bestDist then
					bestDist = cand.dist
					best = cand
				end
			end
		end
	end

	return best
end

-- Jogo 3: remotes do jogo + botao de tiro mobile (FireButton) pro
-- pre-flick antes do frame em que o jogo registra o sample de look.
local function g3UpdateHooks()
	if not g3Events or not g3Events.Parent then
		local ok, ev = pcall(function() return ReplicatedStorage:FindFirstChild("Events") end)
		if ok and ev then g3Events = ev end
	end
	if g3Events then
		if not g3FireRemote then g3FireRemote = g3Events:FindFirstChild("FireWeapon") end
		if not g3AimRemote then g3AimRemote = g3Events:FindFirstChild("AimSample") end
		if not g3PovRemote then
			if not g3PovFolder or not g3PovFolder.Parent then g3PovFolder = g3Events:FindFirstChild("Pov") end
			if g3PovFolder then g3PovRemote = g3PovFolder:FindFirstChild("LookUpdate") end
		end
	end
	if not g3MouseConn then
		pcall(function()
			g3MouseConn = UserInputService.InputBegan:Connect(function(input, processed)
				if processed then return end
				if input.UserInputType == Enum.UserInputType.MouseButton1 then
					g3WantFlick = true
				end
			end)
		end)
	end
	if not g3FireBtn or not g3FireBtn.Parent then
		g3FireBtn = nil
		local now = os.clock()
		if now - g3BtnCheckAt > 0.5 then
			g3BtnCheckAt = now
			local okP, pg = pcall(function() return LocalPlayer:FindFirstChild("PlayerGui") end)
			if okP and pg then
				local okF, btn = pcall(function() return pg:FindFirstChild("FireButton", true) end)
				if okF and btn then g3FireBtn = btn end
				if g3FireBtn then
					pcall(function()
						g3FireBtnConn = g3FireBtn.InputBegan:Connect(function(input)
							local t = input.UserInputType
							if t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1 then
								g3WantFlick = true
							end
						end)
					end)
				end
			end
		end
	end
end

-- ── JOGO 3: hitbox expander (client-side) ─────────────────────────
-- ClientIntegrity (scan a cada ClientPulse) percorre os BaseParts dos
-- characters alheios com atributo RealSize e reporta se Size > RealSize*1.25.
-- Entao ao expandir a gente reescreve o atributo RealSize LOCAL junto
-- (SetAttribute no client nao replica pro server) -> HitboxParts sai vazio.
-- O payload do FireWeapon leva info.Size = Hit.Size; o hook do FireServer
-- troca de volta pelo tamanho original (g3HbxReal[hit]) pra nao entregar
-- a expansao pro server. O centro da hitbox nao muda (Size escala pelo
-- centro), entao Seen/Position/Local continuam coerentes.
local function g3RestoreHitboxes()
	for part, o in pairs(g3HbxOrig) do
		if part.Parent then
			pcall(function() part.Size = o.size end)
			if o.real ~= nil then
				pcall(function() part:SetAttribute("RealSize", o.real) end)
			end
		end
		g3HbxOrig[part] = nil
		g3HbxReal[part] = nil
	end
end

local function g3UpdateHitboxes()
	if not Config.Expand.Enabled then
		if next(g3HbxOrig) ~= nil then pcall(g3RestoreHitboxes) end
		return
	end
	local k = Config.Expand.Factor or 1.6
	if k <= 1.001 then
		if next(g3HbxOrig) ~= nil then pcall(g3RestoreHitboxes) end
		return
	end
	local now = os.clock()
	if now - g3HbxAt < 0.25 then return end
	g3HbxAt = now
	local seen = {}
	for _, pl in ipairs(Players:GetPlayers()) do
		if pl ~= LocalPlayer then
			local okC, char = pcall(function() return pl.Character end)
			if okC and char then
				local okH, hb = pcall(function() return char:FindFirstChild("HitboxHandler") end)
				if okH and hb then
					local okK, kids = pcall(function() return hb:GetChildren() end)
					if okK and kids then
						for _, part in ipairs(kids) do
							local eligible = part:IsA("BasePart")
							if eligible and Config.Expand.HeadOnly then
								eligible = string.find(string.lower(part.Name), "head", 1, true) ~= nil
							end
							if eligible then
								seen[part] = true
								local o = g3HbxOrig[part]
								if not o then
									local okS, sz = pcall(function() return part.Size end)
									if okS and typeof(sz) == "Vector3" then
										local okR, rs = pcall(function() return part:GetAttribute("RealSize") end)
										if not okR or typeof(rs) ~= "Vector3" then rs = nil end
										o = { size = sz, real = rs }
										g3HbxOrig[part] = o
										g3HbxReal[part] = rs or sz
									end
								end
								if o then
									local ns = Vector3.new(o.size.X * k, o.size.Y * k, o.size.Z * k)
									if part.Size ~= ns then
										pcall(function() part.Size = ns end)
									end
									if o.real ~= nil then
										local okA, cur = pcall(function() return part:GetAttribute("RealSize") end)
										if not okA or cur ~= ns then
											pcall(function() part:SetAttribute("RealSize", ns) end)
										end
									end
								end
							end
						end
					end
				end
			end
		end
	end
	for part, o in pairs(g3HbxOrig) do
		if not seen[part] then
			if part.Parent then
				pcall(function() part.Size = o.size end)
				if o.real ~= nil then pcall(function() part:SetAttribute("RealSize", o.real) end) end
			end
			g3HbxOrig[part] = nil
			g3HbxReal[part] = nil
		end
	end
end

-- ── JOGO 3: skin changer (client-side, visual do teu viewmodel) ─────
-- O jogo resolve a skin no modulo EquippedSkins.Get(slot) e o
-- ViewmodelManager.Equip clona Weapons[slot]:FindFirstChild(skin, true).
-- Trocamos SO o retorno do EquippedSkins.Get e re-chamamos o Equip do
-- ViewmodelManager na instancia viva (capturada em GetTracks/Equip/Load).
-- O atributo EquippedMain/EquippedKnife e o ReplicatedStorage ficam
-- intactos, entao o skinState do ClientIntegrity segue reportando a skin
-- real. So skins da MESMA arma (mesmo campo Weapon do StoreConfig) sao
-- oferecidas: assim AnimFolder/atributos do modelo batem com o server.
local g3SkinStore    = nil
local g3SkinTriedAt  = -10
local g3SkinWrapped  = false
local g3SkinWarned   = false
local g3SkinVM       = nil
local g3SkinES       = nil
local g3SkinVMClass  = nil
local g3SkinOrig     = nil
local g3SkinWrap     = nil
local g3SkinApplied  = {}

local function g3SkinLoadStore()
	if g3SkinStore then return g3SkinStore end
	local okM, mods = pcall(function() return ReplicatedStorage:FindFirstChild("Modules") end)
	if not okM or not mods then return nil end
	local okS, sc = pcall(function() return mods:FindFirstChild("StoreConfig") end)
	if not okS or not sc then return nil end
	local okR, st = pcall(require, sc)
	if okR and type(st) == "table" and type(st.Items) == "table" then
		g3SkinStore = st.Items
	end
	return g3SkinStore
end

local function g3SkinSetup()
	if g3SkinWrapped then return true end
	local now = os.clock()
	if now - g3SkinTriedAt < 1 then return false end
	g3SkinTriedAt = now
	local okM, mods = pcall(function() return ReplicatedStorage:FindFirstChild("Modules") end)
	if not okM or not mods then return false end
	local okE, esMod = pcall(function() return mods:FindFirstChild("EquippedSkins") end)
	local okW, wcMod = pcall(function() return mods:FindFirstChild("WeaponController") end)
	local vmMod = nil
	if okW and wcMod then
		local okV, v = pcall(function() return wcMod:FindFirstChild("ViewmodelManager") end)
		if okV then vmMod = v end
	end
	if not (okE and esMod and vmMod) then
		if not g3SkinWarned then
			g3SkinWarned = true
			print("[Nyx] skin changer: modulos EquippedSkins/ViewmodelManager nao achados")
		end
		return false
	end
	local ok1, es = pcall(require, esMod)
	local ok2, vm = pcall(require, vmMod)
	if not (ok1 and ok2 and type(es) == "table" and type(vm) == "table") then return false end
	if type(es.Get) ~= "function" or type(vm.Equip) ~= "function" then return false end

	pcall(g3SkinLoadStore)

	local orig = {
		get = es.Get,
		equip = vm.Equip,
		load = vm.Load,
		getTracks = vm.GetTracks,
	}
	local wrap = {}
	wrap.get = function(slot)
		if Config.Skin.Enabled and (slot == "Main" or slot == "Knife") then
			local pick = Config.Skin[slot]
			if pick ~= nil and pick ~= "" then return pick end
		end
		return orig.get(slot)
	end
	wrap.equip = function(self, slot, ...)
		g3SkinVM = self
		local r = orig.equip(self, slot, ...)
		if slot == "Main" or slot == "Knife" then
			g3SkinApplied[slot] = (Config.Skin.Enabled and Config.Skin[slot]) or nil
		end
		return r
	end
	wrap.load = function(self, ...)
		g3SkinVM = self
		return orig.load(self, ...)
	end
	wrap.getTracks = function(self, ...)
		g3SkinVM = self
		return orig.getTracks(self, ...)
	end
	local okSet = pcall(function()
		es.Get = wrap.get
		vm.Equip = wrap.equip
		if type(orig.load) == "function" then vm.Load = wrap.load end
		if type(orig.getTracks) == "function" then vm.GetTracks = wrap.getTracks end
	end)
	if not okSet then
		pcall(function()
			if es.Get == wrap.get then es.Get = orig.get end
			if vm.Equip == wrap.equip then vm.Equip = orig.equip end
			if type(orig.load) == "function" and vm.Load == wrap.load then vm.Load = orig.load end
			if type(orig.getTracks) == "function" and vm.GetTracks == wrap.getTracks then vm.GetTracks = orig.getTracks end
		end)
		return false
	end
	g3SkinES = es
	g3SkinVMClass = vm
	g3SkinOrig = orig
	g3SkinWrap = wrap
	g3SkinWrapped = true
	print("[Nyx] skin changer pronto")
	return true
end

local function g3SkinUnwrap()
	if not g3SkinWrapped then return end
	g3SkinWrapped = false
	pcall(function()
		if g3SkinES and g3SkinOrig and g3SkinWrap and g3SkinES.Get == g3SkinWrap.get then
			g3SkinES.Get = g3SkinOrig.get
		end
		if g3SkinVMClass and g3SkinOrig and g3SkinWrap then
			if g3SkinVMClass.Equip == g3SkinWrap.equip then g3SkinVMClass.Equip = g3SkinOrig.equip end
			if g3SkinWrap.load and g3SkinVMClass.Load == g3SkinWrap.load then g3SkinVMClass.Load = g3SkinOrig.load end
			if g3SkinWrap.getTracks and g3SkinVMClass.GetTracks == g3SkinWrap.getTracks then g3SkinVMClass.GetTracks = g3SkinOrig.getTracks end
		end
	end)
	g3SkinES = nil
	g3SkinVMClass = nil
	g3SkinOrig = nil
	g3SkinWrap = nil
end

local function g3SkinActiveSlot()
	local vm = g3SkinVM
	if not vm then return nil end
	local viewmodel = vm.viewmodel
	if not viewmodel or not viewmodel.Parent then return nil end
	local okM, m = pcall(function() return viewmodel:FindFirstChild("Main") end)
	if okM and m then return "Main" end
	local okK, k = pcall(function() return viewmodel:FindFirstChild("Knife") end)
	if okK and k then return "Knife" end
	return nil
end

local function g3SkinApplySlot(slot)
	if not IS_G3 then return false end
	if not g3SkinWrapped then g3SkinSetup() end
	if not g3SkinWrapped or not g3SkinOrig or type(g3SkinOrig.equip) ~= "function" then return false end
	local active = g3SkinActiveSlot()
	if not active then return false end
	if slot ~= nil and slot ~= active then return false end
	local vm = g3SkinVM
	-- marca ANTES do Equip do jogo: se der erro, nao fica re-tentando todo frame
	g3SkinApplied[active] = (Config.Skin.Enabled and Config.Skin[active]) or nil
	local ok, model = pcall(g3SkinOrig.equip, vm, active)
	if not ok then return false end
	if model ~= nil then
		pcall(function()
			local sd = model:FindFirstChild("SkinDetail")
			if sd then
				task.spawn(function()
					pcall(function()
						local m = require(sd)
						if m ~= nil and type(m) == "table" and type(m.Equip) == "function" then m.Equip() end
					end)
				end)
			end
		end)
	end
	return true
end

local function g3SkinShutdown()
	if not g3SkinWrapped then return end
	Config.Skin.Enabled = false
	local vm = g3SkinVM
	if vm and vm.viewmodel and vm.viewmodel.Parent and g3SkinOrig and type(g3SkinOrig.equip) == "function" then
		local slot = g3SkinActiveSlot()
		if slot then pcall(g3SkinOrig.equip, vm, slot) end
	end
	g3SkinUnwrap()
end

local function g3SkinWeaponOf(slot)
	local cur = g3Attr(LocalPlayer, "Equipped" .. slot)
	local items = g3SkinLoadStore()
	if items and type(cur) == "string" then
		local it = items[cur]
		if type(it) == "table" and type(it.Weapon) == "string" then return it.Weapon end
	end
	return slot == "Main" and ".30" or "Knife"
end

local function g3SkinOptions(slot)
	local out = { "Original" }
	local items = g3SkinLoadStore()
	if not items then return out end
	local weapon = g3SkinWeaponOf(slot)
	local okW, weapons = pcall(function() return ReplicatedStorage:FindFirstChild("Weapons") end)
	local folder = nil
	if okW and weapons then
		local okF, f = pcall(function() return weapons:FindFirstChild(slot) end)
		if okF then folder = f end
	end
	local keys = {}
	for key, it in pairs(items) do
		if type(key) == "string" and type(it) == "table" and it.ItemType == slot and it.Weapon == weapon then
			local exists = true
			if folder then
				local okK, m = pcall(function() return folder:FindFirstChild(key, true) end)
				exists = okK and m ~= nil
			end
			if exists then keys[#keys + 1] = key end
		end
	end
	table.sort(keys)
	for _, k in ipairs(keys) do out[#out + 1] = k end
	return out
end

-- ── JOGO 4: silent aim / kill aura / hitbox / steering ─────────────
function G4.getShot(item, draw)
	if G4.strike and G4.strike.shot then
		local ok, shot = pcall(G4.strike.shot, item, draw)
		if ok and type(shot) == "table" then return shot end
	end
	return nil
end

function G4.steerFacing(yaw)
	if not (G4.cameraCtl and G4.cameraCtl.setFacingYaw) then return end
	if yaw then
		pcall(G4.cameraCtl.setFacingYaw, yaw)
		G4.facingYaw = true
	elseif G4.facingYaw then
		pcall(G4.cameraCtl.setFacingYaw, nil)
		G4.facingYaw = false
	end
end

function G4.yawTo(fromPos, toPos)
	local dx = toPos.X - fromPos.X
	local dz = toPos.Z - fromPos.Z
	if math.abs(dx) < 1e-4 and math.abs(dz) < 1e-4 then return nil end
	return math.atan2(-dx, -dz)
end

function G4.nextSeq()
	if G4.hand and G4.hand.state then
		local s = G4.hand.state.seq
		if type(s) ~= "number" then s = 0 end
		s = s + 1
		G4.hand.state.seq = s
		return s
	end
	G4.kaSeqFallback = G4.kaSeqFallback + 1
	return 100000 + G4.kaSeqFallback
end

function G4.bodyVel(body)
	if body == nil then return Vector3.new(0, 0, 0) end
	local root = body:FindFirstChild("HumanoidRootPart") or body:FindFirstChild("Torso") or body:FindFirstChild("UpperTorso")
	if root then
		local ok, v = pcall(function() return root.AssemblyLinearVelocity end)
		if ok and typeof(v) == "Vector3" then return v end
		local ok2, v2 = pcall(function() return root.Velocity end)
		if ok2 and typeof(v2) == "Vector3" then return v2 end
	end
	return Vector3.new(0, 0, 0)
end

-- Roda DENTRO do __namecall (FireServer CombatShoot): so tabela, vetor e
-- funcoes Lua puras (Strike.shot) — nenhum method call em Instance/Vector3.
function G4.silentModifyShoot(payload)
	local tgt = G4.target
	if tgt == nil or not Config.Silent.Enabled then return end
	if G4.hand == nil or G4.hand.state == nil then return end
	local item = G4.hand.state.item
	if item == nil then return end
	local draw = payload.draw
	if type(draw) ~= "number" then draw = 1 end
	local shot = G4.getShot(item, draw)
	if shot == nil then return end
	local origin = payload.origin
	if typeof(origin) ~= "Vector3" then return end
	local dir, tof = G4.ballistic(origin, tgt.pos, tgt.vel, shot.speed, shot.gravity, shot.maxFlight or 3)
	if dir == nil then return end
	if tgt.body == nil or tgt.body.Parent == nil then return end
	payload.dir = dir
	local seq = payload.seq
	if seq == nil then return end
	local expire = os.clock() + (shot.maxFlight or 3) + 3
	G4.silentSeqs[seq] = expire
	local point = tgt.pos + tgt.vel * tof
	G4.pendingHits[#G4.pendingHits + 1] = {
		at = os.clock() + math.max(tof, 0.01),
		payload = {
			seq = seq,
			hitT = tof,
			point = point,
			claim = { ref = tgt.ref, part = tgt.partName, point = point },
		},
	}
	local now = os.clock()
	if now - G4.printAt > 0.25 then
		G4.printAt = now
		print(string.format("[Nyx] silent shoot -> ref %s (%s) t=%.3f -> (%.1f, %.1f, %.1f)",
			tostring(tgt.ref), tostring(tgt.partName), tof, point.X, point.Y, point.Z))
	end
end

function G4.flushPending(now)
	if #G4.pendingHits == 0 then return end
	local kept = {}
	for _, item in ipairs(G4.pendingHits) do
		if item.at <= now then
			local seq = item.payload.seq
			if G4.silentSeqs[seq] ~= nil and G4.remoteHit then
				G4.forgedHit[item.payload] = true
				local ok = pcall(function() G4.remoteHit:FireServer(item.payload) end)
				if not ok then G4.forgedHit[item.payload] = nil end
			end
		else
			kept[#kept + 1] = item
		end
	end
	G4.pendingHits = kept
end

function G4.meleeProfile()
	if G4.hand == nil or G4.hand.state == nil or G4.strike == nil or G4.strike.profile == nil then return nil, nil end
	local st = G4.hand.state
	local prof = nil
	if (st.class or "hands") == "hands" then
		local ok, p = pcall(G4.strike.profile, nil)
		if ok then prof = p end
	elseif st.item then
		local ok, p = pcall(G4.strike.profile, st.item)
		if ok then prof = p end
	end
	if prof and (prof.kind == "sword" or prof.kind == "dagger" or prof.kind == "spear" or prof.kind == "hands") then
		return prof, st
	end
	return nil, st
end

function G4.findMeleeTarget(prof)
	-- kill aura de longe: alcanca qualquer inimigo da arena (sem prender no
	-- reach da arma) e manda o swing sozinho; o claim vai direto no alvo.
	local eyePos = G4.eyePos()
	local maxD = 450
	local best, bestD = nil, nil
	for _, body in ipairs(G4.enemyBodies()) do
		if G4.fair(body) then
			local part = G4.aimPart(body, Config.Aimbot.Part == "Head")
			if part then
				local pos = part.Position
				local d = (pos - eyePos).Magnitude
				if d <= maxD and (bestD == nil or d < bestD) then
					local okRef, ref = pcall(function() return body:GetAttribute("Ref") end)
					if okRef and type(ref) == "number" then
						bestD = d
						best = { body = body, ref = ref, part = part, partName = part.Name, pos = pos, dist = d }
					end
				end
			end
		end
	end
	return best
end

function G4.killAura(now)
	local prof, st = G4.meleeProfile()
	if prof == nil then G4.kaTarget = nil; return end
	local tgt = G4.findMeleeTarget(prof)
	G4.kaTarget = tgt
	if tgt == nil then return end
	local interval = (prof.interval or 0.5) + 0.035
	if now - G4.kaLastSwing < interval then return end
	if G4.remoteSwing == nil then return end
	local eyePos = G4.eyePos()
	local pos = tgt.pos
	local dx, dy, dz = pos.X - eyePos.X, pos.Y - eyePos.Y, pos.Z - eyePos.Z
	local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
	if dist < 1e-3 then return end
	local payload = {
		seq = G4.nextSeq(),
		t = Workspace:GetServerTimeNow(),
		slot = st.slot or 1,
		origin = eyePos,
		dir = Vector3.new(dx / dist, dy / dist, dz / dist),
		claim = { ref = tgt.ref, part = tgt.partName, point = pos },
	}
	G4.kaLastSwing = now
	local ok = pcall(function() G4.remoteSwing:FireServer(payload) end)
	if ok then
		local pnow = os.clock()
		if pnow - G4.printAt > 0.5 then
			G4.printAt = pnow
			print(string.format("[Nyx] KA swing -> ref %s (%s) dist=%.1f", tostring(tgt.ref), tostring(tgt.partName), dist))
		end
	end
end

function G4.hbName(name)
	return name == "Head" or name == "Torso" or name == "UpperTorso" or name == "LowerTorso"
		or name == "Left Arm" or name == "Right Arm" or name == "Left Leg" or name == "Right Leg"
		or name == "LeftUpperArm" or name == "LeftLowerArm" or name == "RightUpperArm" or name == "RightLowerArm"
		or name == "LeftUpperLeg" or name == "LeftLowerLeg" or name == "RightUpperLeg" or name == "RightLowerLeg"
end

function G4.clearHitboxes()
	for body, entry in pairs(G4.hbxZones) do
		for _, z in ipairs(entry.zones) do
			if z.fake and z.fake.Parent then
				pcall(function() z.fake:Destroy() end)
			end
		end
		G4.hbxZones[body] = nil
	end
	G4.hbxScale = 0
end

-- Hitbox expander SEM redimensionar o corpo: cria partes invisiveis
-- (Anchored, CanCollide=false, CanQuery=true) com o MESMO nome da parte
-- real, expandidas em volta dela. O pick do jogo faz raycast, cai na
-- hitzone, Context.bodyOf devolve o corpo e Feedback.partName devolve o
-- nome (Head/Torso/...) -> claim valido e ninguem congela.
function G4.updateHitboxes(force)
	if not Config.Expand.Enabled then
		if next(G4.hbxZones) ~= nil or G4.hbxScale ~= 0 then pcall(G4.clearHitboxes) end
		return
	end
	local k = Config.Expand.Factor or 1.6
	if k <= 1.001 then
		if next(G4.hbxZones) ~= nil or G4.hbxScale ~= 0 then pcall(G4.clearHitboxes) end
		return
	end
	local now = os.clock()
	if not force and now - G4.hbxAt < 0.12 and G4.hbxScale == k then return end
	G4.hbxAt = now
	if G4.hbxScale ~= 0 and G4.hbxScale ~= k then
		pcall(G4.clearHitboxes)
	end
	G4.hbxScale = k
	local seenBodies, alive = {}, {}
	for _, body in ipairs(G4.enemyBodies()) do
		if G4.fair(body) then
			seenBodies[body] = true
			local entry = G4.hbxZones[body]
			if entry == nil then
				entry = { zones = {}, byPart = {} }
				G4.hbxZones[body] = entry
			end
			local ok, kids = pcall(function() return body:GetChildren() end)
			if ok and kids then
				for _, src in ipairs(kids) do
					local isPart = src:IsA("BasePart")
					local isFake = false
					if isPart then
						local okA, a = pcall(function() return src:GetAttribute("NyxHB") end)
						isFake = okA and a == true
					end
					if isPart and not isFake and G4.hbName(src.Name)
						and ((not Config.Expand.HeadOnly) or src.Name == "Head") then
						alive[src] = true
						local z = entry.byPart[src]
						if z == nil then
							local sz = src.Size * k
							local created = false
							local fake = nil
							local okN, f = pcall(function() return Instance.new("Part") end)
							if okN and f then
								fake = f
								pcall(function()
									f:SetAttribute("NyxHB", true)
									f.Name = src.Name
									f.Transparency = 1
									f.CanCollide = false
									f.CanTouch = false
									f.CanQuery = true
									f.Anchored = true
									f.Massless = true
									f.CastShadow = false
									f.TopSurface = Enum.SurfaceType.Smooth
									f.BottomSurface = Enum.SurfaceType.Smooth
									f.Size = sz
									f.CFrame = src.CFrame
									f.Parent = body
								end)
								created = fake.Parent == body
							end
							if created then
								z = { fake = fake, src = src, name = src.Name }
								entry.byPart[src] = z
								entry.zones[#entry.zones + 1] = z
							elseif fake and fake.Parent then
								pcall(function() fake:Destroy() end)
							end
						else
							pcall(function()
								z.fake.Size = src.Size * k
								z.fake.CFrame = src.CFrame
							end)
						end
					end
				end
			end
		end
	end
	for body, entry in pairs(G4.hbxZones) do
		if not seenBodies[body] then
			for _, z in ipairs(entry.zones) do
				if z.fake and z.fake.Parent then pcall(function() z.fake:Destroy() end) end
			end
			G4.hbxZones[body] = nil
		else
			local kept = {}
			for _, z in ipairs(entry.zones) do
				if z.src and z.src.Parent ~= nil and alive[z.src] == true then
					kept[#kept + 1] = z
				else
					if z.fake and z.fake.Parent then pcall(function() z.fake:Destroy() end) end
					entry.byPart[z.src] = nil
				end
			end
			entry.zones = kept
		end
	end
end

-- ── ESP de baus (G4) ────────────────────────────────────────────────
-- Baus sao Models com CollectionService tag "Chest" e atributos:
--   ChestId (string), ChestKind (standard/landmark/cache/vault/supply/
--   cornucopia), ChestState ("closed" = nao aberto, "open"/"empty" =
--   aberto), Locked (bool), ClaimedBy.
-- Desenha caixa + nome + distancia so nos "closed". Melhores (cache,
-- vault, supply, cornucopia) em dourado e caixa mais grossa; os comuns
-- (standard, landmark) em verde.
G4.chestBest = {
	cache = true, vault = true, supply = true, cornucopia = true,
}

G4.chestNames = {
	standard = "CHEST",
	landmark = "CHEST",
	cache = "CACHE",
	cornucopia = "CRATE",
	vault = "VAULT CRATE",
	supply = "SUPPLY CRATE",
}

function G4.clearChestESP()
	for model, o in pairs(G4.chestObjs) do
		if o.box then pcall(function() o.box:Remove() end) end
		if o.text then pcall(function() o.text:Remove() end) end
		G4.chestObjs[model] = nil
	end
	G4.chestList = {}
end

function G4.newChestDraw()
	local o = {}
	pcall(function()
		local b = Drawing.new("Square")
		b.Thickness = 1
		b.Filled = false
		b.Color = Color3.fromRGB(0, 255, 140)
		b.Visible = false
		b.Position = Vector2.new(0, 0)
		b.Size = Vector2.new(0, 0)
		o.box = b
	end)
	pcall(function()
		local t = Drawing.new("Text")
		t.Text = ""
		t.Color = Color3.fromRGB(0, 255, 140)
		t.Size = 13
		t.Center = true
		t.Outline = true
		t.OutlineColor = Color3.fromRGB(0, 0, 0)
		t.Visible = false
		t.Position = Vector2.new(0, 0)
		o.text = t
	end)
	return o
end

function G4.hideChestDraw(o)
	if o.box then pcall(function() o.box.Visible = false end) end
	if o.text then pcall(function() o.text.Visible = false end) end
end

function G4.updateChestESP(now)
	local objs = G4.chestObjs
	if not (Config.Chests and Config.Chests.Enabled) then
		if next(objs) ~= nil then pcall(G4.clearChestESP) end
		return
	end
	local cs = G4.cs
	local cam = Camera
	if not cs or not cam then return end

	if now - G4.chestScanAt >= 0.25 then
		G4.chestScanAt = now
		local list = {}
		local live = {}
		local okT, tagged = pcall(function() return cs:GetTagged("Chest") end)
		if okT and type(tagged) == "table" then
			for _, model in ipairs(tagged) do
				if model.Parent ~= nil and model:IsA("Model") then
					local okS, state = pcall(function() return model:GetAttribute("ChestState") end)
					if okS and state == "closed" then
						local okK, kind = pcall(function() return model:GetAttribute("ChestKind") end)
						if not okK or type(kind) ~= "string" then kind = "standard" end
						live[model] = true
						list[#list + 1] = { model = model, kind = kind }
					end
				end
			end
		end
		G4.chestList = list
		for model, o in pairs(objs) do
			if not live[model] then
				if o.box then pcall(function() o.box:Remove() end) end
				if o.text then pcall(function() o.text:Remove() end) end
				objs[model] = nil
			end
		end
	end

	local vp = cam.ViewportSize
	local camPos = cam.CFrame.Position
	local margin = 120
	for _, ent in ipairs(G4.chestList) do
		local model = ent.model
		local o = objs[model]
		if model.Parent == nil then
			if o then G4.hideChestDraw(o) end
		else
			local okP, pivot = pcall(function() return model:GetPivot() end)
			local show = false
			if okP and pivot then
				local pp = cam:WorldToViewportPoint(pivot.Position)
				show = pp.Z > 0 and pp.X >= -margin and pp.X <= vp.X + margin and pp.Y >= -margin and pp.Y <= vp.Y + margin
			end
			if not show then
				if o then G4.hideChestDraw(o) end
			else
				local minX, minY, maxX, maxY = nil, nil, nil, nil
				local bcf = nil
				local okB, cf, sz = pcall(function() return model:GetBoundingBox() end)
				if okB and cf and sz then
					bcf = cf
					local hx, hy, hz = sz.X * 0.5, sz.Y * 0.5, sz.Z * 0.5
					local any = false
					minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
					for _, sx in ipairs({ -1, 1 }) do
						for _, sy in ipairs({ -1, 1 }) do
							for _, sz2 in ipairs({ -1, 1 }) do
								local sp = cam:WorldToViewportPoint(cf * Vector3.new(sx * hx, sy * hy, sz2 * hz))
								if sp.Z > 0 then
									any = true
									if sp.X < minX then minX = sp.X end
									if sp.X > maxX then maxX = sp.X end
									if sp.Y < minY then minY = sp.Y end
									if sp.Y > maxY then maxY = sp.Y end
								end
							end
						end
					end
					if not any then minX = nil end
				end
				if minX then
					if o == nil then
						o = G4.newChestDraw()
						objs[model] = o
					end
					local best = G4.chestBest[ent.kind] == true
					local col = best and Color3.fromRGB(255, 170, 0) or Color3.fromRGB(0, 255, 140)
					local pad = 2
					minX, minY, maxX, maxY = minX - pad, minY - pad, maxX + pad, maxY + pad
					if o.box then
						pcall(function()
							local b = o.box
							b.Position = toDraw(Vector2.new(minX, minY))
							b.Size = Vector2.new(maxX - minX, maxY - minY)
							b.Color = col
							b.Thickness = best and 2 or 1
							b.Visible = true
						end)
					end
					if o.text then
						local w = (bcf.Position - camPos).Magnitude
						local nm = G4.chestNames[ent.kind] or "CHEST"
						pcall(function()
							local t = o.text
							t.Text = string.format("%s  %dm", nm, math.floor(w + 0.5))
							t.Color = col
							t.Position = toDraw(Vector2.new((minX + maxX) * 0.5, minY - 6))
							t.Visible = true
						end)
					end
				elseif o then
					G4.hideChestDraw(o)
				end
			end
		end
	end
end

function G4.onFrame(now)
	if not IS_G4 then return end
	pcall(G4.updateChestESP, now)
	if not G4.ensure() then return end

	if not Config.Silent.Enabled then
		if next(G4.silentSeqs) ~= nil then G4.silentSeqs = {} end
		if #G4.pendingHits > 0 then G4.pendingHits = {} end
	end
	G4.flushPending(now)

	-- cache do alvo do silent (silentTarget montado no onFrame)
	if Config.Silent.Enabled and silentTarget and silentTarget.character and silentTarget.character.Parent then
		local okV, vel = pcall(G4.bodyVel, silentTarget.character)
		G4.target = {
			body = silentTarget.character,
			ref = silentTarget.ref,
			partName = silentTarget.partName,
			pos = silentTarget.position,
			vel = (okV and typeof(vel) == "Vector3") and vel or Vector3.new(0, 0, 0),
		}
	else
		G4.target = nil
	end

	if now - G4.pruneAt > 1 then
		G4.pruneAt = now
		local dead = nil
		for seq, exp in pairs(G4.silentSeqs) do
			if now > exp then
				if dead == nil then dead = {} end
				dead[#dead + 1] = seq
			end
		end
		if dead then for _, seq in ipairs(dead) do G4.silentSeqs[seq] = nil end end
	end

	if Config.KillAura.Enabled then
		pcall(G4.killAura, now)
	else
		G4.kaTarget = nil
	end

	pcall(G4.updateHitboxes)

	-- steering do corpo (validacao de facing/aim do server): kill aura
	-- manda; senao o silent gira o corpo enquanto carrega arco/lanca/blowgun
	local desiredYaw = nil
	if Config.KillAura.Enabled and G4.kaTarget then
		desiredYaw = G4.yawTo(G4.eyePos(), G4.kaTarget.pos)
	elseif Config.Silent.Enabled and G4.target and G4.hand and G4.hand.state then
		local st = G4.hand.state
		local c = st.class
		if (c == "bow" or c == "blowgun" or c == "spear" or c == "throw")
			and (st.drawing or st.raised or st.aiming or st.throwWant or st.spearDown) then
			desiredYaw = G4.yawTo(G4.eyePos(), G4.target.pos)
		end
	end
	G4.steerFacing(desiredYaw)
end

-- ── JOGO 6 (placeId 102368661723518): arena WC ─────────────────────
-- Modulos do jogo lidos por require (cache do client, tudo em pcall):
--   ReplicatedStorage.WC.Config  (Materials[].power, Movesets, WeaponTypes)
--   ReplicatedStorage.WC.Recipes (sortIds / build / stats)
--   ReplicatedStorage.WC.Moves   (combo(moveset, index).hit)
-- Remotes em ReplicatedStorage.WC.Remotes: Swing, HitReport, Craft, Equip,
-- Sync, GetData, Reveal.
local G6 = {
	ready = false, tryAt = -10,
	_sh = nil, _shSrc = nil, atkAt = -10, atkErr = nil, atkOk = false, dbgAt = -10,
	swingN = 0, reportN = 0, hitN = 0, missN = 0, lastForcedRank = nil,
	lastSwingAt = -10, manAt = -10, manN = 0, manualId = 0,
	cfgMod = nil, recipes = nil, moves = nil,
	remoteSwing = nil, remoteHit = nil, remoteCraft = nil, remoteEquip = nil,
	remoteSync = nil, remoteGetData = nil, remoteReveal = nil,
	revealConn = nil, syncConn = nil,
	claimed = {}, claimedAt = nil, askAt = -100, sparks = nil,
	-- kill aura
	scanAt = -10, kaList = {}, kaAimPos = nil, kaNearest = nil, kaNearestD = 0,
	attacking = false, aimHooked = false, origAimPoint = nil,
	pendingSwingId = nil, pendingSwingAt = 0, stampedId = nil, pendingHitDelay = 0.14,
	reportedSwing = nil,
	-- auto block (reativo aos FX Swing/Special de inimigo)
	abUntil = 0, abHeld = false, abAt = -10, abStart = 0, abRetry = 0, abN = 0,
	abChar = nil, abGuardBase = nil, abDbgAt = -10,
	remoteBlock = nil, remoteFX = nil, remoteFXFast = nil, fxConn = nil, fxFastConn = nil,
	-- hitbox expander
	hbSaved = {}, hbAt = -10,
	-- auto craft
	craft = { busy = false, token = nil, gen = 0, begunAt = 0, lastAt = -100, fails = 0, done = false, lastKey = nil, lastResult = nil, lastElements = nil, lastChoice = nil },
}

function G6.onSync(data)
	if type(data) ~= "table" then return end
	if type(data.claimed) == "table" then
		local set = {}
		for _, id in ipairs(data.claimed) do
			if type(id) == "string" then set[id] = true end
		end
		G6.claimed = set
		G6.claimedAt = os.clock()
	end
	if type(data.sparks) == "number" then G6.sparks = data.sparks end
end

function G6.onReveal(kind, ...)
	local c = G6.craft
	if kind == "weapon" then
		if not c.busy then return end
		local key = ...
		c.busy = false
		c.token = nil
		c.gen = c.gen + 1
		c.lastAt = os.clock()
		c.lastKey = key
		c.lastResult = "ok"
		c.fails = 0
		if Config.WcCraft.Loop == false then c.done = true end
		if Config.WcCraft.Equip and type(key) == "string" and key ~= "" and G6.remoteEquip then
			task.delay(0.8, function()
				if Config.WcCraft.Enabled then
					pcall(function() G6.remoteEquip:FireServer(key, 1) end)
				end
			end)
		end
	elseif kind == "beat" then
		if not c.busy then return end
		local token, idx, zone, startTime = ...
		if c.token ~= nil and c.token ~= token then return end
		c.token = token
		G6.scheduleStrike(token, idx, zone, startTime)
	elseif kind == "choices" then
		if not c.busy then return end
		local token, choices, elements = ...
		if c.token ~= nil and c.token ~= token then return end
		c.token = token
		local forcedNow = G6.isForcedType()
		if forcedNow and type(choices) == "table" then
			local has = false
			for i = 1, #choices do if choices[i] == forcedNow then has = true; break end end
			if not has then G6.missN = (G6.missN or 0) + 1 end
		end
		local idx, name = G6.pickChoice(choices, elements)
		if not idx then return end
		c.lastChoice = name
		task.delay(0.6, function()
			if c.busy and c.token == token then
				pcall(function() G6.remoteCraft:FireServer("choose", token, idx) end)
			end
		end)
	elseif kind == "fail" then
		if not c.busy then return end
		c.busy = false
		c.token = nil
		c.gen = c.gen + 1
		c.lastAt = os.clock()
		c.fails = (c.fails or 0) + 1
		c.lastResult = "fail"
	end
end

function G6.scheduleStrike(token, idx, zone, startTime)
	if type(idx) ~= "number" or type(zone) ~= "number" or type(startTime) ~= "number" then return end
	local period = 1.35 - idx * 0.17
	if period <= 0 then return end
	-- agulha: x = ((t - start)/period) % 2 ; pos = min(x, 2 - x) — bate em
	-- zone em t = start + (2k + zone)*period e start + (2k + 2 - zone)*period.
	local nowS = Workspace:GetServerTimeNow()
	local minT = math.max(nowS + 0.025, startTime + 0.14)
	local best = nil
	for k = 0, 6 do
		local t1 = startTime + (k * 2 + zone) * period
		local t2 = startTime + (k * 2 + 2 - zone) * period
		if t1 >= minT and (best == nil or t1 < best) then best = t1 end
		if t2 >= minT and (best == nil or t2 < best) then best = t2 end
	end
	if not best then return end
	local c = G6.craft
	c.gen = c.gen + 1
	local gen = c.gen
	local lead = 0.005
	task.delay(math.max(0, best - lead - nowS), function()
		if c.gen ~= gen or not c.busy then return end
		while true do
			if c.gen ~= gen or not c.busy then return end
			local n = Workspace:GetServerTimeNow()
			if n >= best - lead then break end
			local left = best - lead - n
			if left > 0.02 then task.wait(0.004) else task.wait() end
		end
		pcall(function() G6.remoteCraft:FireServer("strike", token, idx, Workspace:GetServerTimeNow()) end)
	end)
end

function G6.isForcedType()
	local mode = Config.WcCraft.Mode or ""
	if mode == "" or mode == "Maior DPS" or mode == "Maior alcance" or mode == "Espada (Sword/Katana/Greatsword)" then
		return nil
	end
	return mode
end

function G6.elemLeanShare(C, elemId, typeId)
	local row = C.Lean and C.Lean[elemId]
	if type(row) ~= "table" then return 0 end
	local w = tonumber(row[typeId]) or 0
	if w <= 0 then return 0 end
	local sum = 0
	for _, v in pairs(row) do sum = sum + (tonumber(v) or 0) end
	if sum <= 0 then return 0 end
	return w / sum
end

function G6.pickChoice(choices, elements)
	if type(choices) ~= "table" then return nil end
	local mode = Config.WcCraft.Mode or "Maior DPS"
	local recipes = G6.recipes
	local forced = G6.isForcedType()
	if forced then
		for i = 1, #choices do
			if choices[i] == forced then
				local name = forced
				if recipes and type(recipes.build) == "function" then
					local ok, w = pcall(recipes.build, forced, elements or {}, 0)
					if ok and type(w) == "table" and w.name then name = w.name end
				end
				return i, name
			end
		end
		-- forma pedida nao veio nas opcoes: cai no maior DPS
	end
	local bestI, bestScore, bestName = nil, -1e18, nil
	for i = 1, #choices do
		local id = choices[i]
		local score, name = 0, tostring(id)
		if recipes and type(recipes.build) == "function" and type(recipes.stats) == "function" then
			local ok, w = pcall(recipes.build, id, elements or {}, 0)
			if ok and type(w) == "table" then
				name = w.name or name
				local okS, st = pcall(recipes.stats, w)
				if okS and type(st) == "table" then
					score = (mode == "Maior alcance") and (tonumber(st.range) or 0) or (tonumber(st.dps) or 0)
				end
				if mode == "Espada (Sword/Katana/Greatsword)" then
					local t = w.typeId or id
					if t == "Sword" or t == "Katana" or t == "Greatsword" or t == "Frostblade" then
						score = score + 100000
					end
				end
			end
		end
		if score > bestScore then bestScore = score; bestI = i; bestName = name end
	end
	return bestI, bestName
end

function G6.fallbackClaimed()
	if G6.claimedAt ~= nil then return end
	local sparks = tonumber(LocalPlayer:GetAttribute("Sparks")) or 0
	local set = {}
	if G6.cfgMod and type(G6.cfgMod.Materials) == "table" then
		for _, m in ipairs(G6.cfgMod.Materials) do
			if (tonumber(m.unlock) or 0) <= 0 or sparks >= (tonumber(m.unlock) or 0) then
				if type(m.id) == "string" then set[m.id] = true end
			end
		end
	end
	G6.claimed = set
	G6.claimedAt = os.clock()
end

function G6.askData(now)
	if now - (G6.askAt or -100) < 2 then return end
	G6.askAt = now
	if not G6.remoteGetData then G6.fallbackClaimed(); return end
	task.spawn(function()
		local ok, ret = pcall(function() return G6.remoteGetData:InvokeServer() end)
		if ok then pcall(G6.onSync, ret) end
		if G6.claimedAt == nil then task.wait(0.6) end
		if G6.claimedAt == nil then G6.fallbackClaimed() end
	end)
end

function G6.bestElements()
	local C = G6.cfgMod
	if not C or type(C.Materials) ~= "table" then return nil end
	local set = G6.claimed or {}
	local avail = {}
	for _, m in ipairs(C.Materials) do
		if m.kind == "element" and type(m.id) == "string" and ((tonumber(m.unlock) or 0) <= 0 or set[m.id] == true) then
			avail[#avail + 1] = m
		end
	end
	table.sort(avail, function(a, b)
		local pa = tonumber(a.power) or tonumber(a.unlock) or 0
		local pb = tonumber(b.power) or tonumber(b.unlock) or 0
		if pa ~= pb then return pa > pb end
		return (tonumber(a.order) or tonumber(a.k) or 0) > (tonumber(b.order) or tonumber(b.k) or 0)
	end)
	local want = 3
	if LocalPlayer:GetAttribute("Pass_FourthElement") == true and (tonumber(LocalPlayer:GetAttribute("Tut")) or 10) >= 10 then
		want = 4
	end
	local forced = G6.isForcedType()
	if forced and type(C.Lean) == "table" then
		-- forma forcada (ex: Katana): escolhe elementos que puxam pra essa
		-- forma no Recipes.odds; testa combinacoes e pega a que coloca a
		-- forma dentro das 3 opcoes (de preferencia em 1o).
		local pool = {}
		for _, m in ipairs(avail) do
			local sh = G6.elemLeanShare(C, m.id, forced)
			if sh > 0 then
				pool[#pool + 1] = { id = m.id, share = sh, power = tonumber(m.power) or 0 }
			end
		end
		table.sort(pool, function(a, b)
			if a.share ~= b.share then return a.share > b.share end
			return a.power > b.power
		end)
		local maxPool = math.min(#pool, 10)
		if maxPool >= 3 then
			local oddsFn = G6.recipes and G6.recipes.odds
			local bestIds, bestRank, bestPower, bestN = nil, 99, -1, 0
			local function evalCombo(c1, c2, c3, c4)
				local ids = { c1.id, c2.id, c3.id }
				if c4 then ids[4] = c4.id end
				local sumPower = c1.power + c2.power + c3.power + (c4 and c4.power or 0)
				local rank = 99
				if type(oddsFn) == "function" then
					local ok, res = pcall(oddsFn, ids, 0)
					if ok and type(res) == "table" then
						for k = 1, math.min(3, #res) do
							if res[k].id == forced then rank = k; break end
						end
					end
				else
					rank = 1
				end
				local better = false
				if rank < bestRank then
					better = true
				elseif rank == bestRank then
					if rank <= 3 then
						if #ids > bestN then better = true
						elseif #ids == bestN and sumPower > bestPower then better = true end
					elseif sumPower > bestPower then
						better = true
					end
				end
				if better then
					bestRank = rank
					bestPower = sumPower
					bestN = #ids
					bestIds = ids
				end
			end
			local sizes = {}
			if want == 4 and maxPool >= 4 then sizes[#sizes + 1] = 4 end
			if maxPool >= 3 then sizes[#sizes + 1] = 3 end
			for _, size in ipairs(sizes) do
				for a = 1, maxPool - size + 1 do
					local ca = pool[a]
					for b = a + 1, maxPool - size + 2 do
						local cb = pool[b]
						if size == 3 then
							for c = b + 1, maxPool do
								evalCombo(ca, cb, pool[c], nil)
							end
						else
							for c = b + 1, maxPool - 1 do
								local cc = pool[c]
								for d = c + 1, maxPool do
									evalCombo(ca, cb, cc, pool[d])
								end
							end
						end
					end
				end
			end
			if bestIds then
				if G6.recipes and type(G6.recipes.sortIds) == "function" then
					local ok, sorted = pcall(G6.recipes.sortIds, bestIds)
					if ok and type(sorted) == "table" then bestIds = sorted end
				end
				G6.lastForcedRank = bestRank
				return bestIds
			end
		end
		-- poucos elementos com lean pra forma: usa os com lean primeiro e completa por poder
		local out = {}
		for k = 1, math.min(want, #pool) do out[#out + 1] = pool[k].id end
		for _, m in ipairs(avail) do
			if #out >= want then break end
			local dup = false
			for _, id in ipairs(out) do if id == m.id then dup = true; break end end
			if not dup then out[#out + 1] = m.id end
		end
		if #out >= 3 then
			if G6.recipes and type(G6.recipes.sortIds) == "function" then
				local ok, sorted = pcall(G6.recipes.sortIds, out)
				if ok and type(sorted) == "table" then out = sorted end
			end
			G6.lastForcedRank = nil
			return out
		end
	end
	local out = {}
	for i = 1, math.min(want, #avail) do out[i] = avail[i].id end
	if #out < 3 then return nil end
	if G6.recipes and type(G6.recipes.sortIds) == "function" then
		local ok, sorted = pcall(G6.recipes.sortIds, out)
		if ok and type(sorted) == "table" then out = sorted end
	end
	G6.lastForcedRank = nil
	return out
end

function G6.updateCraft(now)
	local c = G6.craft
	if not Config.WcCraft.Enabled then
		if c.busy then
			c.gen = c.gen + 1
			c.busy = false
			c.token = nil
		end
		return
	end
	local inMatch = LocalPlayer:GetAttribute("InMatch") ~= nil
	local ch = LocalPlayer.Character
	local inArena = ch ~= nil and ch:GetAttribute("InArena") == true
	if inMatch or inArena then return end
	if c.busy then
		if now - c.begunAt > 9 then
			c.busy = false
			c.token = nil
			c.gen = c.gen + 1
			c.lastAt = now
			c.lastResult = "timeout"
			c.fails = (c.fails or 0) + 1
		end
		return
	end
	if Config.WcCraft.Loop == false and c.done then return end
	if G6.claimedAt == nil then G6.askData(now); if G6.claimedAt == nil then return end end
	local wait = (tonumber(Config.WcCraft.Delay) or 2) + math.min((c.fails or 0) * 1.5, 8)
	if now - (c.lastAt or -100) < wait then return end
	local elems = G6.bestElements()
	if not elems then return end
	c.gen = c.gen + 1
	c.busy = true
	c.token = nil
	c.begunAt = now
	c.lastResult = "begin"
	c.lastElements = elems
	pcall(function() G6.remoteCraft:FireServer("begin", elems) end)
end

function G6.restoreHitboxes()
	for model, s in pairs(G6.hbSaved) do
		pcall(function()
			if model.Parent then
				model:SetAttribute("HitRadius", s.r)
				model:SetAttribute("HitHeight", s.h)
			end
		end)
	end
	G6.hbSaved = {}
	G6.hbAt = -10
end

function G6.updateHitboxes(now)
	if not Config.WcHit.Enabled then
		if next(G6.hbSaved) ~= nil then G6.restoreHitboxes() end
		return
	end
	if now - G6.hbAt < 0.3 then return end
	G6.hbAt = now
	local radius = tonumber(Config.WcHit.Radius) or 0
	local height = tonumber(Config.WcHit.Height) or 0
	local myChar = LocalPlayer.Character
	local seen = {}
	local function apply(model)
		if model == myChar then return end
		if not model:FindFirstChildOfClass("Humanoid") then return end
		if not model:FindFirstChild("HumanoidRootPart") then return end
		local s = G6.hbSaved[model]
		if not s then
			s = { r = model:GetAttribute("HitRadius"), h = model:GetAttribute("HitHeight") }
			G6.hbSaved[model] = s
		end
		if radius > 0 and model:GetAttribute("HitRadius") ~= radius then
			pcall(function() model:SetAttribute("HitRadius", radius) end)
		end
		if height > 0 and model:GetAttribute("HitHeight") ~= height then
			pcall(function() model:SetAttribute("HitHeight", height) end)
		end
		seen[model] = true
	end
	for _, pl in ipairs(Players:GetPlayers()) do
		if pl ~= LocalPlayer and pl.Character then apply(pl.Character) end
	end
	local bots = Workspace:FindFirstChild("Bots")
	if bots then
		for _, m in ipairs(bots:GetChildren()) do
			if m:IsA("Model") then apply(m) end
		end
	end
	for model, s in pairs(G6.hbSaved) do
		if not seen[model] then
			pcall(function()
				if model.Parent then
					model:SetAttribute("HitRadius", s.r)
					model:SetAttribute("HitHeight", s.h)
				end
			end)
			G6.hbSaved[model] = nil
		end
	end
end

function G6.senv()
	if G6._sh ~= nil and G6._sh ~= false then
		local okA, acts = pcall(function() return G6._sh.WCActions end)
		if okA and type(acts) == "table" and type(acts.Attack) == "function" then return G6._sh end
		G6._sh = false
		G6._shAt = os.clock()
		return nil
	end
	if G6._sh == false and os.clock() - (G6._shAt or -10) < 1 then return nil end
	G6._shAt = os.clock()
	local cands, names = {}, {}
	local function add(t, name)
		if type(t) ~= "table" then return end
		for i = 1, #cands do if cands[i] == t then return end end
		cands[#cands + 1] = t
		names[#names + 1] = name
	end
	pcall(function() add(shared, "shared") end)
	if type(getgenv) == "function" then
		pcall(function()
			local g = getgenv()
			if type(g) == "table" then add(g.shared, "getgenv.shared") end
		end)
	end
	if type(getrenv) == "function" then
		pcall(function()
			local r = getrenv()
			if type(r) == "table" then add(r.shared, "getrenv.shared") end
		end)
	end
	if type(getfenv) == "function" then
		local fns = {}
		if G6.recipes and type(G6.recipes.build) == "function" then fns[#fns + 1] = G6.recipes.build end
		if G6.recipes and type(G6.recipes.stats) == "function" then fns[#fns + 1] = G6.recipes.stats end
		if G6.moves and type(G6.moves.combo) == "function" then fns[#fns + 1] = G6.moves.combo end
		for i = 1, #fns do
			pcall(function()
				local e = getfenv(fns[i])
				if type(e) == "table" then
					local ok, sv = pcall(function() return e.shared end)
					if ok then add(sv, "getfenv") end
				end
			end)
		end
	end
	if type(getsenv) == "function" then
		pcall(function()
			local ps = LocalPlayer and LocalPlayer:FindFirstChild("PlayerScripts")
			if ps then
				local wcc = ps:FindFirstChild("WCClient")
				if wcc then
					local e = getsenv(wcc)
					if type(e) == "table" then
						local ok, sv = pcall(function() return e.shared end)
						if ok then add(sv, "getsenv") end
					end
				end
			end
		end)
	end
	for i = 1, #cands do
		local c = cands[i]
		local ok, acts = pcall(function() return c.WCActions end)
		if ok and type(acts) == "table" and type(acts.Attack) == "function" then
			G6._sh = c
			G6._shSrc = names[i]
			return c
		end
	end
	for i = 1, #cands do
		local c = cands[i]
		local ok, acts = pcall(function() return c.WCActions end)
		if ok and type(acts) == "table" then
			G6._sh = c
			G6._shSrc = names[i]
			return c
		end
	end
	G6._sh = false
	G6._shSrc = nil
	return nil
end

function G6.setAttack(on)
	G6.attacking = on == true
	local sh = G6.senv()
	if not sh then G6.atkOk = false; G6.atkErr = "sem shared"; return end
	local acts = sh.WCActions
	if type(acts) ~= "table" or type(acts.Attack) ~= "function" then
		G6.atkOk = false
		G6.atkErr = "sem WCActions.Attack"
		return
	end
	local ok, err = pcall(acts.Attack, on == true)
	G6.atkOk = ok and true or false
	if ok then G6.atkErr = nil else G6.atkErr = tostring(err) end
end

function G6.installAim()
	if G6.aimHooked then return end
	local sh = G6.senv()
	if not sh then return end
	G6.origAimPoint = sh.WCAimPoint
	sh.WCAimPoint = function()
		if G6.kaAimPos then return G6.kaAimPos end
		local f = G6.origAimPoint
		if type(f) == "function" then
			local ok, v = pcall(f)
			if ok then return v end
		end
		return nil
	end
	G6.aimHooked = true
end

function G6.restoreAim()
	if not G6.aimHooked then return end
	local sh = G6.senv()
	if sh then sh.WCAimPoint = G6.origAimPoint end
	G6.aimHooked = false
	G6.origAimPoint = nil
end

function G6.scanTargets()
	local list = {}
	G6.kaNearest = nil
	G6.kaNearestD = 0
	G6.kaAimPos = nil
	local myChar = LocalPlayer.Character
	local myHrp = myChar and myChar:FindFirstChild("HumanoidRootPart")
	if not myChar or not myHrp then G6.kaList = list; return end
	local myPos = myHrp.Position
	local range = tonumber(Config.WcAura.Range) or 12
	local function test(model)
		if model == myChar then return end
		local hum = model:FindFirstChildOfClass("Humanoid")
		if not hum or hum.Health <= 0 then return end
		local hrp = model:FindFirstChild("HumanoidRootPart")
		if not hrp then return end
		if model:GetAttribute("InArena") ~= true then return end
		local d = (hrp.Position - myPos).Magnitude
		if d <= range then
			list[#list + 1] = model
			if G6.kaNearest == nil or d < G6.kaNearestD then
				G6.kaNearest = model
				G6.kaNearestD = d
				G6.kaAimPos = hrp.Position
			end
		end
	end
	for _, pl in ipairs(Players:GetPlayers()) do
		if pl ~= LocalPlayer and pl.Character then test(pl.Character) end
	end
	local bots = Workspace:FindFirstChild("Bots")
	if bots then
		for _, m in ipairs(bots:GetChildren()) do
			if m:IsA("Model") then test(m) end
		end
	end
	G6.kaList = list
end

function G6.appendHits(list)
	local src = G6.kaList
	if type(src) ~= "table" or #src == 0 or type(list) ~= "table" then return end
	for i = 1, #src do
		local c = src[i]
		local found = false
		for j = 1, #list do
			if list[j] == c then found = true; break end
		end
		if not found then list[#list + 1] = c end
	end
end

-- Auto block: usa o Block do jogo (WCActions.Block quando da; senao manda
-- direto no remote Block) e segura so durante a janela do golpe inimigo.
function G6.setBlock(on, force)
	on = on == true
	if not force and G6.abHeld == on then return end
	if on then
		local ch = LocalPlayer.Character
		local now = os.clock()
		G6.abHeld = true
		G6.abChar = ch
		if not force then
			G6.abStart = now
			G6.abRetry = 0
		end
		if ch then
			local okG, gb = pcall(function() return ch:GetAttribute("GuardBroken") end)
			if okG then G6.abGuardBase = gb end
		end
		local sh = G6.senv()
		local okAct = false
		if sh then
			local okA, acts = pcall(function() return sh.WCActions end)
			if okA and type(acts) == "table" and type(acts.Block) == "function" then
				pcall(acts.Block, true)
				local okR, held = pcall(function() return sh.WCBlockHeld end)
				okAct = okR and held == true
			end
		end
		if not okAct then
			-- act(true) recusa quando busy() ou shared inacessivel: vai direto
			if G6.remoteBlock then pcall(function() G6.remoteBlock:FireServer(true) end) end
			if sh then pcall(function() sh.WCBlockHeld = true; sh.WCHoldingBlock = true end) end
		end
		G6.abAt = os.clock()
	else
		G6.abHeld = false
		G6.abChar = nil
		G6.abGuardBase = nil
		local sh = G6.senv()
		local okAct = false
		if sh then
			local okA, acts = pcall(function() return sh.WCActions end)
			if okA and type(acts) == "table" and type(acts.Block) == "function" then
				local okR, held = pcall(function() return sh.WCBlockHeld end)
				if okR and held == true then
					pcall(acts.Block, false)
					okAct = true
				end
			end
		end
		if not okAct then
			if G6.remoteBlock then pcall(function() G6.remoteBlock:FireServer(false) end) end
			if sh then pcall(function() sh.WCBlockHeld = false; sh.WCHoldingBlock = false end) end
		end
		G6.abAt = os.clock()
	end
end

function G6.onFX(kind, a1, a2, a3)
	if not Config.WcBlock.Enabled then return end
	if kind ~= "Swing" and kind ~= "Special" then return end
	local ch = a1
	if typeof(ch) ~= "Instance" then return end
	local okM, isModel = pcall(function() return ch:IsA("Model") end)
	if not okM or not isModel then return end
	local my = LocalPlayer.Character
	if not my or ch == my then return end
	if my:GetAttribute("InArena") ~= true then return end
	if ch:GetAttribute("InArena") ~= true then return end
	if ch:GetAttribute("Vanished") then return end
	local mm = my:GetAttribute("Match")
	if mm ~= nil and ch:GetAttribute("Match") == mm and ch:GetAttribute("Team") == my:GetAttribute("Team") then
		return
	end
	local myHrp = my:FindFirstChild("HumanoidRootPart")
	local hrp = ch:FindFirstChild("HumanoidRootPart")
	if not myHrp or not hrp then return end
	local mp, ep = myHrp.Position, hrp.Position
	local ddx, ddz = mp.X - ep.X, mp.Z - ep.Z
	local dist = math.sqrt(ddx * ddx + ddz * ddz)
	local range = tonumber(Config.WcBlock.Range) or 18
	if dist > range then return end
	if dist > 1.5 then
		local okL, cf = pcall(function() return hrp.CFrame end)
		if okL and cf then
			local look = cf.LookVector
			local lm = math.sqrt(look.X * look.X + look.Z * look.Z)
			if lm > 0.01 then
				local dotv = (look.X * ddx + look.Z * ddz) / (lm * dist)
				if dotv < -0.15 then return end
			end
		end
	end
	local hold = 0.45
	if kind == "Swing" then
		local moveset = type(a2) == "string" and a2 or "Fists"
		local combo = tonumber(a3) or 1
		if G6.moves and type(G6.moves.combo) == "function" then
			local okC, mv = pcall(G6.moves.combo, moveset, combo)
			if okC and type(mv) == "table" and type(mv.hit) == "number" then
				hold = math.clamp(mv.hit + 0.18, 0.28, 1.0)
			end
		end
	else
		local name = type(a2) == "string" and a2 or nil
		if name and G6.moves then
			local sp = nil
			if type(G6.moves.SpecialGo) == "table" then sp = tonumber(G6.moves.SpecialGo[name]) end
			if not sp and type(G6.moves.Specials) == "table" and type(G6.moves.Specials[name]) == "table" then
				sp = tonumber(G6.moves.Specials[name].hit)
			end
			if sp then hold = math.clamp(sp + 0.22, 0.30, 1.1) end
		end
	end
	local now = os.clock()
	local untilT = now + hold
	if untilT > (G6.abUntil or 0) then G6.abUntil = untilT end
	G6.abN = (G6.abN or 0) + 1
	if not G6.abHeld then pcall(G6.setBlock, true) end
	if now - (G6.abDbgAt or -10) >= 2 then
		G6.abDbgAt = now
		print(string.format("[Nyx] AB %s d=%.1f hold=%.2f segurando=%s total=%d", kind, dist, hold, G6.abHeld and "sim" or "nao", G6.abN))
	end
end

function G6.onFrame(now)
	if not IS_G6 then return end
	if not G6.ensure() then return end

	-- auto block: segura enquanto a janela do golpe inimigo nao passa
	if G6.abHeld then
		local ch = LocalPlayer.Character
		local keep = Config.WcBlock.Enabled == true and now < (G6.abUntil or 0)
		if keep then
			if not ch or ch ~= G6.abChar then
				keep = false
			elseif ch:GetAttribute("InArena") ~= true then
				keep = false
			else
				local hum = ch:FindFirstChildOfClass("Humanoid")
				if not hum or hum.Health <= 0 then keep = false end
			end
		end
		if keep then
			local okG, gb = pcall(function() return ch:GetAttribute("GuardBroken") end)
			if okG and gb ~= G6.abGuardBase then keep = false; G6.abUntil = 0 end
		end
		if keep then
			local okB, blk = pcall(function() return ch:GetAttribute("Blocking") end)
			local confirmed = okB and blk == true
			if not confirmed then
				if now - (G6.abStart or 0) >= 0.6 then
					keep = false
				elseif now - (G6.abAt or 0) >= 0.12 and (G6.abRetry or 0) < 2 then
					G6.abRetry = (G6.abRetry or 0) + 1
					pcall(G6.setBlock, true, true)
				end
			end
		end
		if not keep then pcall(G6.setBlock, false) end
	end
	if not Config.WcBlock.Enabled then G6.abUntil = 0 end

	if Config.WcAura.Enabled then
		if now - G6.scanAt >= 0.1 then
			G6.scanAt = now
			pcall(G6.scanTargets)
		end
		if G6.kaAimPos then
			if not G6.aimHooked then pcall(G6.installAim) end
			-- Attack(true) do jogo recusa quando busy/UI aberta/dialogo; insiste ate pegar
			if now - (G6.atkAt or -10) >= 0.05 then
				G6.atkAt = now
				pcall(G6.setAttack, true)
			end
			-- fallback: sem WCActions.Attack (shared do executor != shared do jogo)
			-- ou sem swing ha 0.75s, dispara Swing na mao igual o trySwing
			local stalled = now - (G6.lastSwingAt or -10) > 0.75
			if (not G6.atkOk or stalled) and G6.remoteSwing and not G6.abHeld and now - (G6.manAt or -10) >= 0.30 then
				G6.manAt = now
				local ch = LocalPlayer.Character
				local hum = ch and ch:FindFirstChildOfClass("Humanoid")
				if hum and hum.Health > 0 then
					local id = (tonumber(G6.manualId) or 0) + 1
					G6.manualId = id
					G6.manN = (G6.manN or 0) + 1
					pcall(function() G6.remoteSwing:FireServer(G6.kaAimPos, id) end)
				end
			end
		else
			if G6.attacking then pcall(G6.setAttack, false) end
		end
		if now - (G6.dbgAt or 0) >= 2 then
			G6.dbgAt = now
			pcall(function()
				local shd = G6.senv()
				local envf = (type(getrenv) == "function" and "R" or "-") .. (type(getfenv) == "function" and "F" or "-") .. (type(getsenv) == "function" and "S" or "-") .. (type(getgenv) == "function" and "G" or "-")
				print(string.format("[Nyx] KA alvos=%d aim=%s swings=%d man=%d inj=%d atk=%s src=%s env=%s err=%s atkUntil=%.2f",
					#G6.kaList, G6.kaAimPos and "sim" or "nao",
					G6.swingN or 0, G6.manN or 0, G6.hitN or 0,
					G6.atkOk and "native" or "manual",
					tostring(G6._shSrc or "-"), envf,
					tostring(G6.atkErr or "-"),
					tonumber(shd and shd.WCAttackUntil) or 0))
			end)
		end
		if G6.pendingSwingId ~= nil then
			if G6.pendingSwingId ~= G6.stampedId then
				G6.stampedId = G6.pendingSwingId
				G6.pendingSwingAt = now
				G6.pendingHitDelay = 0.14
			end
			local sh2 = G6.senv()
			local pred = sh2 and sh2.WCPred
			if type(pred) == "table" and pred.serial == G6.pendingSwingId and type(pred.moveset) == "string" and G6.moves and type(G6.moves.combo) == "function" then
				local okM, c = pcall(G6.moves.combo, pred.moveset, pred.combo or 1)
				if okM and type(c) == "table" and type(c.hit) == "number" then
					G6.pendingHitDelay = c.hit
				end
			end
			if G6.pendingSwingId == G6.reportedSwing then
				G6.pendingSwingId = nil
			elseif now >= G6.pendingSwingAt + G6.pendingHitDelay + 0.06 then
				local id = G6.pendingSwingId
				local list = {}
				for i = 1, #G6.kaList do list[i] = G6.kaList[i] end
				G6.pendingSwingId = nil
				if #list > 0 and G6.remoteHit then
					G6.hitN = (G6.hitN or 0) + 1
					pcall(function() G6.remoteHit:FireServer(list, { up = false, air = false }, id) end)
				end
			end
		end
	else
		if G6.attacking then pcall(G6.setAttack, false) end
		if G6.aimHooked then pcall(G6.restoreAim) end
		G6.kaAimPos = nil
		if #G6.kaList > 0 then G6.kaList = {} end
		G6.pendingSwingId = nil
	end

	pcall(G6.updateHitboxes, now)
	pcall(G6.updateCraft, now)
end

function G6.ensure()
	if G6.ready then return true end
	local now = os.clock()
	if now - G6.tryAt < 1 then return false end
	G6.tryAt = now
	local okW, wc = pcall(function() return ReplicatedStorage:FindFirstChild("WC") end)
	if not okW or not wc then return false end
	local okR, rem = pcall(function() return wc:FindFirstChild("Remotes") end)
	if okR and rem then
		if not G6.remoteSwing then G6.remoteSwing = rem:FindFirstChild("Swing") end
		if not G6.remoteHit then G6.remoteHit = rem:FindFirstChild("HitReport") end
		if not G6.remoteCraft then G6.remoteCraft = rem:FindFirstChild("Craft") end
		if not G6.remoteEquip then G6.remoteEquip = rem:FindFirstChild("Equip") end
		if not G6.remoteSync then G6.remoteSync = rem:FindFirstChild("Sync") end
		if not G6.remoteGetData then G6.remoteGetData = rem:FindFirstChild("GetData") end
		if not G6.remoteReveal then G6.remoteReveal = rem:FindFirstChild("Reveal") end
		if not G6.remoteBlock then G6.remoteBlock = rem:FindFirstChild("Block") end
		if not G6.remoteFX then G6.remoteFX = rem:FindFirstChild("FX") end
		if not G6.remoteFXFast then G6.remoteFXFast = rem:FindFirstChild("FXFast") end
	end
	if not G6.cfgMod then
		local m = wc:FindFirstChild("Config")
		if m then
			local ok, mod = pcall(require, m)
			if ok and type(mod) == "table" then G6.cfgMod = mod end
		end
	end
	if not G6.recipes then
		local m = wc:FindFirstChild("Recipes")
		if m then
			local ok, mod = pcall(require, m)
			if ok and type(mod) == "table" then G6.recipes = mod end
		end
	end
	if not G6.moves then
		local m = wc:FindFirstChild("Moves")
		if m then
			local ok, mod = pcall(require, m)
			if ok and type(mod) == "table" then G6.moves = mod end
		end
	end
	if G6.remoteSync and not G6.syncConn then
		local ok, conn = pcall(function()
			return G6.remoteSync.OnClientEvent:Connect(function(data)
				pcall(G6.onSync, data)
			end)
		end)
		if ok then G6.syncConn = conn end
	end
	if G6.remoteReveal and not G6.revealConn then
		local ok, conn = pcall(function()
			return G6.remoteReveal.OnClientEvent:Connect(function(kind, ...)
				local args = table.pack(...)
				pcall(G6.onReveal, kind, table.unpack(args, 1, args.n))
			end)
		end)
		if ok then G6.revealConn = conn end
	end
	local function bindFX(remote, field)
		if not remote or G6[field] then return end
		local ok, conn = pcall(function()
			return remote.OnClientEvent:Connect(function(...)
				local a, b, c, d = ...
				if IS_G6 then pcall(G6.onFX, a, b, c, d) end
			end)
		end)
		if ok then G6[field] = conn end
	end
	bindFX(G6.remoteFX, "fxConn")
	bindFX(G6.remoteFXFast, "fxFastConn")
	G6.ready = (G6.remoteSwing ~= nil and G6.remoteHit ~= nil and G6.remoteCraft ~= nil and G6.cfgMod ~= nil)
	return G6.ready
end

function G6.shutdown()
	if G6.attacking then pcall(G6.setAttack, false) end
	if G6.abHeld then pcall(G6.setBlock, false) end
	G6.abUntil = 0
	pcall(G6.restoreAim)
	pcall(G6.restoreHitboxes)
	if G6.revealConn then pcall(function() G6.revealConn:Disconnect() end); G6.revealConn = nil end
	if G6.syncConn then pcall(function() G6.syncConn:Disconnect() end); G6.syncConn = nil end
	if G6.fxConn then pcall(function() G6.fxConn:Disconnect() end); G6.fxConn = nil end
	if G6.fxFastConn then pcall(function() G6.fxFastConn:Disconnect() end); G6.fxFastConn = nil end
	if G6.craft then
		G6.craft.gen = G6.craft.gen + 1
		G6.craft.busy = false
		G6.craft.token = nil
	end
end

-- ── JOGO 7 (placeId 98460615002477): Make Anything (auto mix) ────────
-- Fonte da verdade: ItemData (ReplicatedStorage.Shared) com Items[id] =
-- {n=nome, t=tier}, Recipes["a,b"] = resultado (Key ordena a<=b), IsBase
-- (Starters Fire/Water/Earth/Air + Unlocks Life@3, Metal@10, Cold@22,
-- Magic@37, Time@55, Space@100 achados), Combine(a,b). O perfil vem de
-- Remotes.GetState:InvokeServer() = {found={ids...}, pw, pwAt, ...} e
-- cada mistura é Remotes.Merge:InvokeServer(a, b) = {ok=true, count=...}.
-- A board local é só UI: o server valida a receita e grava a descoberta
-- no Merge. O auto make escolhe pares ainda não descobertos com os dois
-- ingredientes disponíveis (found ou base destravada), chama Merge em
-- fila (mesmo retry 6x do serverMerge do jogo) e espelha found local.
-- A lista/UI do jogo só reflete o novo found no próximo GetState (rejoin);
-- o perfil no servidor já fica com as descobertas na hora.
local G7 = {
	ready = false, tryAt = -10,
	data = nil, buildCount = nil,
	remoteState = nil, remoteMerge = nil,
	found = {}, foundSet = {}, pwSet = {}, pwAt = nil,
	synced = false, unlockAt = {}, unlockList = {},
	recipes = {}, byResult = {},
	gen = 0, running = false, syncReq = false,
	plan = nil, planTarget = 0,
	badUntil = {}, failN = 0, backoffUntil = 0, idleN = 0,
	stepN = 0, cntDbgAt = -10,
	status = "auto make desligado", info = "", ui = nil,
}

function G7.itemName(id)
	local d = G7.data
	local it = d and d.Items and d.Items[id]
	if type(it) == "table" and it.n ~= nil then return tostring(it.n) end
	return "#" .. tostring(id)
end

function G7.pushUI()
	local ui = G7.ui
	if not ui then return end
	pcall(function()
		if ui.status and ui.status.Parent then ui.status.Text = G7.status end
		if ui.info and ui.info.Parent then ui.info.Text = G7.info end
	end)
end

function G7.say(msg)
	G7.status = msg or ""
	G7.pushUI()
end

function G7.pairBad(key)
	local t = G7.badUntil[key]
	return t ~= nil and t > os.clock()
end

function G7.indexRecipes()
	local d = G7.data
	if not d or type(d.Recipes) ~= "table" or type(d.Items) ~= "table" then return end
	local list, byRes = {}, {}
	for key, r in pairs(d.Recipes) do
		local sa, sb = string.match(tostring(key), "^(%d+),(%d+)$")
		local a, b = tonumber(sa), tonumber(sb)
		if a and b and type(r) == "number" and d.Items[r] ~= nil then
			local pr = { a, b, r, key = a .. "," .. b }
			list[#list + 1] = pr
			local lst = byRes[r]
			if not lst then lst = {}; byRes[r] = lst end
			lst[#lst + 1] = pr
		end
	end
	table.sort(list, function(x, y)
		if x[3] ~= y[3] then return x[3] < y[3] end
		if x[1] ~= y[1] then return x[1] < y[1] end
		return x[2] < y[2]
	end)
	local function tierOf(id)
		local it = d.Items[id]
		return (it and tonumber(it.t)) or 0
	end
	for _, lst in pairs(byRes) do
		table.sort(lst, function(x, y)
			local sx, sy = tierOf(x[1]) + tierOf(x[2]), tierOf(y[1]) + tierOf(y[2])
			if sx ~= sy then return sx < sy end
			if x[1] ~= y[1] then return x[1] < y[1] end
			return x[2] < y[2]
		end)
	end
	G7.recipes = list
	G7.byResult = byRes
	G7.buildCount = d.Count
end

function G7.buildUnlocks()
	local d = G7.data
	local list, at = {}, {}
	for _, u in ipairs((d and d.Unlocks) or {}) do
		if type(u) == "table" and type(u.id) == "number" then
			local a = tonumber(u.at) or 0
			if G7.pwAt and G7.pwAt[tostring(u.id)] ~= nil then
				a = tonumber(G7.pwAt[tostring(u.id)]) or a
			end
			at[u.id] = a
			list[#list + 1] = { id = u.id, at = a }
		end
	end
	table.sort(list, function(x, y)
		if x.at ~= y.at then return x.at < y.at end
		return x.id < y.id
	end)
	G7.unlockAt = at
	G7.unlockList = list
end

function G7.isBase(id)
	local d = G7.data
	return d ~= nil and d.IsBase ~= nil and d.IsBase[id] == true
end

function G7.avail(id, extra)
	if type(id) ~= "number" then return false end
	if G7.foundSet[id] or (extra and extra[id]) then return true end
	if G7.isBase(id) then
		local at = G7.unlockAt[id]
		if at == nil then return true end -- starter
		return #G7.found >= at or (G7.pwSet and G7.pwSet[id] == true)
	end
	return false
end

function G7.applyState(st)
	if type(st) ~= "table" or type(st.found) ~= "table" then return false end
	local arr, set = {}, {}
	for _, v in ipairs(st.found) do
		local n = tonumber(v)
		if n then arr[#arr + 1] = n; set[n] = true end
	end
	G7.found = arr
	G7.foundSet = set
	G7.pwSet = {}
	if type(st.pw) == "table" then
		for _, v in ipairs(st.pw) do
			local n = tonumber(v)
			if n then G7.pwSet[n] = true end
		end
	end
	G7.pwAt = type(st.pwAt) == "table" and st.pwAt or nil
	G7.synced = true
	G7.buildUnlocks()
	G7.plan = nil
	return true
end

function G7.sync()
	if not G7.remoteState then return false end
	local ok, st = pcall(function() return G7.remoteState:InvokeServer() end)
	if ok then return G7.applyState(st) end
	return false
end

function G7.totalFound()
	local d = G7.data
	if not d then return 0, 0 end
	local secretN = 0
	for id in pairs(G7.foundSet) do
		if d.Secret and d.Secret[id] then secretN = secretN + 1 end
	end
	local total = (tonumber(d.Count) or 0)
		- #((d.Starters) or {})
		- #((d.Unlocks) or {})
		- (tonumber(d.SecretCount) or 0)
		+ secretN
	if total < #G7.found then total = #G7.found end
	return #G7.found, total
end

function G7.readyPair()
	for _, pr in ipairs(G7.recipes) do
		local r = pr[3]
		if not G7.foundSet[r] and not G7.isBase(r) and not G7.pairBad(pr.key)
			and G7.avail(pr[1]) and G7.avail(pr[2]) then
			return pr
		end
	end
	return nil
end

function G7.readyStats()
	local seen, n = {}, 0
	for _, pr in ipairs(G7.recipes) do
		local r = pr[3]
		if not seen[r] and not G7.foundSet[r] and not G7.isBase(r) and not G7.pairBad(pr.key)
			and G7.avail(pr[1]) and G7.avail(pr[2]) then
			seen[r] = true
			n = n + 1
		end
	end
	return n
end

function G7.updateInfo(extra)
	local found, total = G7.totalFound()
	local txt = string.format("Descobertos %d/%d · prontos %d", found, total, G7.readyStats())
	if extra and extra ~= "" then txt = txt .. " · " .. extra end
	G7.info = txt
	G7.pushUI()
end

-- Plano pro alvo: DFS com backtracking sobre byResult; cada passo só usa
-- ingrediente já disponível ou que outro passo anterior do plano produz.
function G7.planFor(target)
	local d = G7.data
	if not d or type(target) ~= "number" or target <= 0 or not d.Items or not d.Items[target] then return nil end
	if G7.foundSet[target] or G7.isBase(target) then return nil end
	local steps, planned, visiting = {}, {}, {}
	local function tryPlan(id, pl, buf)
		if pl[id] == true or G7.avail(id) then return true end
		if visiting[id] then return false end
		local plist = G7.byResult[id]
		if not plist or #plist == 0 then return false end
		visiting[id] = true
		local okOut = false
		for _, pr in ipairs(plist) do
			if not okOut and not G7.pairBad(pr.key) then
				local pl2 = {}
				for k in pairs(pl) do pl2[k] = true end
				local buf2 = {}
				if tryPlan(pr[1], pl2, buf2) and tryPlan(pr[2], pl2, buf2) then
					buf2[#buf2 + 1] = pr
					pl2[id] = true
					for _, s in ipairs(buf2) do buf[#buf + 1] = s end
					for k in pairs(pl2) do pl[k] = true end
					okOut = true
				end
			end
		end
		visiting[id] = nil
		return okOut
	end
	if not tryPlan(target, planned, steps) or #steps == 0 then return nil end
	return steps
end

function G7.nextStep()
	local target = tonumber(Config.AutoMake.Target) or 0
	if target > 0 and G7.data and G7.data.Items and G7.data.Items[target] then
		if G7.foundSet[target] then return nil, "done", target end
		if G7.planTarget ~= target then
			G7.plan = nil
			G7.planTarget = target
		end
		if G7.plan and #G7.plan == 0 then G7.plan = nil end
		if not G7.plan then
			G7.plan = G7.planFor(target)
		end
		if G7.plan then
			local pick = nil
			for _, pr in ipairs(G7.plan) do
				local r = pr[3]
				if not G7.foundSet[r] then
					if G7.avail(pr[1]) and G7.avail(pr[2]) and not G7.pairBad(pr.key) then
						pick = pr
						break
					elseif not G7.pairBad(pr.key) then
						G7.plan = nil
						return nil, "replan"
					end
				end
			end
			if pick then return pick, "plan" end
			G7.plan = nil
			return nil, "replan"
		end
		-- sem plano direto: se ainda falta destravar item-base, descobre
		-- qualquer par livre até o threshold e tenta planejar de novo
		local locked = false
		for _, u in ipairs(G7.unlockList) do
			if #G7.found < u.at and not (G7.pwSet and G7.pwSet[u.id]) then
				locked = true
				break
			end
		end
		if locked then
			local pr = G7.readyPair()
			if pr then return pr, "unlock" end
		end
		return nil, "noplan", target
	end
	if G7.planTarget ~= 0 then
		G7.plan = nil
		G7.planTarget = 0
	end
	local pr = G7.readyPair()
	if pr then return pr, "free" end
	return nil, "stuck"
end

function G7.invoke(a, b, gen)
	local why = nil
	for i = 1, 6 do
		if G7.gen ~= gen or not Config.AutoMake.Enabled then return nil, "cancel" end
		local ok, resp = pcall(function() return G7.remoteMerge:InvokeServer(a, b) end)
		if ok and type(resp) == "table" and resp.ok then return resp end
		why = ok and "recusado" or tostring(resp)
		if i < 6 then task.wait(i * 0.4) end
	end
	return nil, "fail", why
end

function G7.run(gen)
	-- sincroniza o found real do servidor antes de comecar
	local tries = 0
	while G7.gen == gen and Config.AutoMake.Enabled do
		if not G7.ready then G7.ready = G7.ensure() end
		if G7.ready then
			G7.say("sincronizando descobertas...")
			if G7.sync() then break end
		else
			G7.say("aguardando ItemData/Remotes do jogo...")
		end
		tries = tries + 1
		if tries >= 6 then
			tries = 0
			G7.say("GetState falhou — tentando de novo...")
		end
		task.wait(1)
	end
	if G7.gen ~= gen then return end
	local tgt0 = tonumber(Config.AutoMake.Target) or 0
	G7.updateInfo(tgt0 > 0 and ("alvo: " .. G7.itemName(tgt0)) or "")
	G7.say("auto make ligado")
	local lastInfoAt = 0
	while G7.gen == gen and Config.AutoMake.Enabled do
		if not G7.ready then
			G7.ready = G7.ensure()
		end
		if not G7.ready then
			G7.say("aguardando ItemData/Remotes do jogo...")
			task.wait(0.5)
		else
			local now = os.clock()
			if G7.syncReq then
				G7.syncReq = false
				G7.say("sincronizando descobertas...")
				if G7.sync() then
					G7.updateInfo()
					G7.say("descobertas sincronizadas")
				else
					G7.say("GetState falhou (tento de novo depois)")
				end
			end
			if now < G7.backoffUntil then
				task.wait(0.2)
			else
				local step, mode, extra = G7.nextStep()
				if not step then
					if mode == "done" then
						local nm = G7.itemName(extra)
						print("[Nyx] AM alvo concluido: " .. nm)
						Config.AutoMake.Enabled = false
						if G7.ui and G7.ui.toggle then pcall(function() G7.ui.toggle.Set(false) end) end
						G7.say("alvo pronto: " .. nm)
						G7.updateInfo("alvo concluído: " .. nm)
						break
					elseif mode == "replan" then
						task.wait(0.05)
					elseif mode == "noplan" or mode == "stuck" then
						G7.idleN = (G7.idleN or 0) + 1
						if mode == "noplan" then
							local nm = G7.itemName(extra)
							G7.say("sem receita alcançável pra " .. nm .. " agora (faltam itens-base?)")
						else
							local found, total = G7.totalFound()
							G7.say(string.format("nada novo pra descobrir agora (%d/%d) — aguardando...", found, total))
						end
						G7.updateInfo()
						task.wait(2)
						if G7.gen == gen and G7.idleN % 5 == 0 then
							G7.idleN = 0
							G7.sync()
						end
					end
				else
					local a, b, r = step[1], step[2], step[3]
					local na, nb, nr = G7.itemName(a), G7.itemName(b), G7.itemName(r)
					G7.say(string.format("misturando %s + %s -> %s", na, nb, nr))
					local resp, err, why = G7.invoke(a, b, gen)
					if G7.gen ~= gen then break end
					if resp then
						local isNew = not G7.foundSet[r]
						if isNew then
							G7.foundSet[r] = true
							G7.found[#G7.found + 1] = r
						end
						G7.stepN = G7.stepN + 1
						G7.failN = 0
						G7.idleN = 0
						G7.plan = nil
						local tier = (G7.data.Items[r] and G7.data.Items[r].t) or "?"
						print(string.format("[Nyx] AM %s%s = %s + %s (t%s) found=%d",
							isNew and "novo " or "", nr, na, nb, tostring(tier), #G7.found))
						G7.say(string.format("%s%s = %s + %s", isNew and "novo: " or "ok: ", nr, na, nb))
						if resp.count ~= nil and tonumber(resp.count) ~= #G7.found and os.clock() - G7.cntDbgAt > 5 then
							G7.cntDbgAt = os.clock()
							print(string.format("[Nyx] AM count server=%s local=%d (se persistir, usa Sincronizar)",
								tostring(resp.count), #G7.found))
						end
						if not isNew or G7.stepN % 10 == 0 or os.clock() - lastInfoAt > 1 then
							lastInfoAt = os.clock()
							G7.updateInfo()
						end
					elseif err == "cancel" then
						break
					else
						local key = step.key or (a .. "," .. b)
						G7.badUntil[key] = os.clock() + 60
						G7.failN = G7.failN + 1
						G7.plan = nil
						print(string.format("[Nyx] AM falhou %s + %s -> %s (%s)", na, nb, nr, tostring(why or err)))
						G7.say(string.format("Merge recusou %s + %s (tento outro par)", na, nb))
						if G7.failN >= 4 then
							G7.failN = 0
							G7.backoffUntil = os.clock() + 3
							G7.say("muitos Merges recusados — pausa de 3s e re-sync")
							G7.sync()
						end
					end
					-- intervalo entre misturas
					local delay = math.clamp(tonumber(Config.AutoMake.Delay) or 0.5, 0.2, 5)
					local wake = os.clock() + delay
					while G7.gen == gen and Config.AutoMake.Enabled and os.clock() < wake do
						local left = wake - os.clock()
						task.wait(left < 0.05 and left or 0.05)
					end
				end
			end
		end
	end
end

function G7.start()
	if G7.running then
		G7.syncReq = true
		return
	end
	G7.gen = G7.gen + 1
	local gen = G7.gen
	G7.running = true
	task.spawn(function()
		local ok, err = pcall(G7.run, gen)
		if G7.gen == gen then G7.running = false end
		if not ok then
			print("[Nyx] AM erro: " .. tostring(err))
			G7.say("erro: " .. tostring(err))
			Config.AutoMake.Enabled = false
			if G7.ui and G7.ui.toggle then pcall(function() G7.ui.toggle.Set(false) end) end
		end
	end)
end

function G7.stop()
	G7.gen = G7.gen + 1
	G7.running = false
	G7.plan = nil
	G7.syncReq = false
	G7.say("auto make desligado")
	G7.updateInfo()
end

function G7.ensure()
	if G7.ready then
		if G7.data and G7.buildCount ~= G7.data.Count then pcall(G7.indexRecipes) end
		return true
	end
	local now = os.clock()
	if now - G7.tryAt < 0.5 then return false end
	G7.tryAt = now
	local okS, shared = pcall(function() return ReplicatedStorage:FindFirstChild("Shared") end)
	if okS and shared and not G7.data then
		local m = shared:FindFirstChild("ItemData")
		if m then
			local ok, mod = pcall(require, m)
			if ok and type(mod) == "table" and type(mod.Recipes) == "table" and type(mod.Items) == "table" then
				G7.data = mod
				G7.indexRecipes()
				G7.buildUnlocks()
			end
		end
	end
	local okR, rem = pcall(function() return ReplicatedStorage:FindFirstChild("Remotes") end)
	if okR and rem then
		if not G7.remoteState then G7.remoteState = rem:FindFirstChild("GetState") end
		if not G7.remoteMerge then G7.remoteMerge = rem:FindFirstChild("Merge") end
	end
	if G7.data and G7.buildCount ~= G7.data.Count then pcall(G7.indexRecipes) end
	G7.ready = (G7.data ~= nil and G7.remoteState ~= nil and G7.remoteMerge ~= nil)
	return G7.ready
end

function G7.shutdown()
	G7.stop()
	G7.ui = nil
end

-- ── JOGO 8 (placeId 100528969248837): luta M1 + craft de habilidades ──
-- Remotes em ReplicatedStorage.Modules.Packages.BridgeKet.RemoteEvent
-- (Combat, Ability, Funnel) e ...RemoteFunction.Crafting. O BridgeKet só
-- repassa: Combat:FireServer("M1"|"M1Hit"|..., payload) e
-- Crafting:InvokeServer("Craft", id) = {Ok=true} ou {Ok=false, Reason=...}.
--   M1: CombatController (Modules.Client.Game.CombatController) exporta
--   SetPunchHeld(bool): o Heartbeat repete M1 enquanto held; depois de
--   M1.Startup (0.18s) o cliente roda localHitbox (caixa
--   CombatConfig.M1.HitboxSize em torno de Authority.Seen(root) *
--   CFrame.new(0,0,-M1.HitboxOffset)) e manda Combat("M1Hit", {Targets,
--   Punch, Swing}) — só se achou alguém.
--   Kill aura: SetPunchHeld(true) com alvo válido no alcance, AutoRotate
--   desligado + HRP olhando pro mais perto; o M1Hit do jogo é completado
--   com todos os alvos válidos do alcance e, se o jogo não mandou M1Hit
--   (hitbox local vazia), o hub manda um com esses alvos.
--   Hitbox expander: altera CombatConfig.M1.HitboxSize/HitboxOffset (a
--   mesma tabela que o CombatController requer).
--   Craft: CraftingData.Recipes = todos os pares e triplas dos 14
--   fundamentais (Mind ativo via MindSwitch). DataController.Data tem
--   owned_fundamentals, crafted_abilities e hotbar. Craft não consome
--   fundamentais; o cliente tenta 4x com task.wait(1.1) se Reason ==
--   "slow_down". SetLoadout = {slot1, slot2, slot3} (ids ou "").
local G8 = {
	ready = false, saidReady = false, tryAt = -10,
	remoteCombat = nil, remoteCraft = nil, remoteFunnel = nil,
	cc = nil, ccfg = nil, cdata = nil, acfg = nil, dc = nil,
	startupDelay = 0.25,
	gen = 0, auraRunning = false, auraHeld = false,
	kaList = {}, hitList = {}, kaTarget = nil, kaStatus = "kill aura desligada",
	hitStatus = "hitbox desligada", hitReach = "hitbox original (7×7×7, offset 3.5)",
	faceHum = nil, faceAuto = nil,
	lastM1 = nil, m1Swing = -1, fbAt = 0, fbPunch = 1, hitSwing = -1,
	m1N = 0, extraN = 0, hitSentN = 0, hitOkN = 0, lastHitAt = 0, hitConn = nil,
	tickErr = 0, lastSayAt = 0,
	hitOrigSize = nil, hitOrigOffset = nil, hitApplied = false,
	cgen = 0, craftRunning = false, craftedLocal = {}, badUntil = {},
	scoreCache = {}, craftStatus = "auto craft desligado", craftNext = "",
	craftLog = {}, craftDone = 0, idleN = 0, hb = nil, hbLast = nil,
	ui = nil,
}

function G8.pushUI()
	local ui = G8.ui
	if not ui then return end
	pcall(function()
		if ui.auraStatus and ui.auraStatus.Parent then ui.auraStatus.Text = G8.kaStatus end
		if ui.hitStatus and ui.hitStatus.Parent then ui.hitStatus.Text = G8.hitStatus end
		if ui.hitReach and ui.hitReach.Parent then ui.hitReach.Text = G8.hitReach end
		if ui.craftStatus and ui.craftStatus.Parent then ui.craftStatus.Text = G8.craftStatus end
		if ui.craftNext and ui.craftNext.Parent then ui.craftNext.Text = G8.craftNext end
		if ui.craftLog and ui.craftLog.Parent then ui.craftLog.Text = table.concat(G8.craftLog, "\n") end
	end)
end

function G8.sayAura(msg)
	G8.kaStatus = msg or ""
	G8.pushUI()
end

function G8.sayHit(msg)
	G8.hitStatus = msg or ""
	G8.pushUI()
end

-- nomes do que falta carregar (aparece no status quando ensure() falha)
function G8.missing()
	local t = {}
	if not G8.remoteCombat then t[#t + 1] = "Combat" end
	if not G8.remoteFunnel then t[#t + 1] = "Funnel" end
	if not G8.remoteCraft then t[#t + 1] = "Crafting (RemoteFunction)" end
	if not G8.ccfg then t[#t + 1] = "CombatConfig" end
	if not G8.cdata then t[#t + 1] = "CraftingData" end
	if not G8.acfg then t[#t + 1] = "AbilityConfig" end
	if not G8.dc then t[#t + 1] = "DataController" end
	if not G8.cc then t[#t + 1] = "CombatController" end
	if #t == 0 then return "módulos do jogo ainda carregando" end
	return table.concat(t, ", ")
end

function G8.logCraft(msg)
	local log = G8.craftLog
	log[#log + 1] = tostring(msg)
	while #log > 4 do table.remove(log, 1) end
	print("[Nyx] G8 " .. tostring(msg))
	G8.pushUI()
end

function G8.sayCraft(msg, nextTxt)
	G8.craftStatus = msg or ""
	if nextTxt ~= nil then G8.craftNext = nextTxt end
	G8.pushUI()
end

function G8.abilityName(id)
	local c = G8.cdata
	if c and type(c.RecipeById) == "table" and c.RecipeById[id] then
		return tostring(c.RecipeById[id].Name or id)
	end
	return tostring(id)
end

-- Acha remotes/modulos do jogo. BridgeKet: RemoteEvent tem um filho por
-- bridge (Combat, Funnel, ...) e o FireServer manda ("topico", ...); o
-- RemoteFunction e UM so, compartilhado — o nome do bridge vai como 1o
-- argumento: Crafting:InvokeServer("Crafting", "Craft"|"SetLoadout", ...).
-- Modulos em Modules.Shared (CombatConfig, CraftingData, AbilityConfig) e
-- Modules.Client (CombatController, Core.DataController).
function G8.ensure()
	if G8.ready then
		if G8.remoteCombat and G8.remoteCombat.Parent and G8.remoteCraft and G8.remoteCraft.Parent
			and G8.remoteFunnel and G8.remoteFunnel.Parent and G8.ccfg and G8.cdata
			and G8.acfg and G8.dc and G8.cc then
			if not G8.hitConn then pcall(G8.bindHits) end
			if G8.ccfg and Config.G8Hit.Enabled and not G8.hitApplied then pcall(G8.applyHitbox) end
			return true
		end
		G8.ready = false
	end
	local now = os.clock()
	if now - G8.tryAt < 0.5 then return false end
	G8.tryAt = now
	local modules = ReplicatedStorage:FindFirstChild("Modules")
	if not modules then return false end
	local pkgs = modules:FindFirstChild("Packages")
	if pkgs then
		local bridge = pkgs:FindFirstChild("BridgeKet")
		if bridge then
			local evFolder = bridge:FindFirstChild("RemoteEvent")
			if evFolder then
				if not G8.remoteCombat or not G8.remoteCombat.Parent then
					G8.remoteCombat = evFolder:FindFirstChild("Combat")
				end
				if not G8.remoteFunnel or not G8.remoteFunnel.Parent then
					G8.remoteFunnel = evFolder:FindFirstChild("Funnel")
				end
			end
			if not G8.remoteCraft or not G8.remoteCraft.Parent then
				local rf = bridge:FindFirstChild("RemoteFunction")
				if rf and rf:IsA("RemoteFunction") then G8.remoteCraft = rf end
			end
		end
	end
	local shared = modules:FindFirstChild("Shared")
	if shared then
		if not G8.ccfg then
			local m = shared:FindFirstChild("CombatConfig")
			if m then
				local ok, mod = pcall(require, m)
				if ok and type(mod) == "table" and type(mod.M1) == "table" then G8.ccfg = mod end
			end
		end
		if not G8.cdata then
			local m = shared:FindFirstChild("CraftingData")
			if m then
				local ok, mod = pcall(require, m)
				if ok and type(mod) == "table" and type(mod.Recipes) == "table" then G8.cdata = mod end
			end
		end
		if not G8.acfg then
			local m = shared:FindFirstChild("AbilityConfig")
			if m then
				local ok, mod = pcall(require, m)
				if ok and type(mod) == "table" and type(mod.Abilities) == "table" then G8.acfg = mod end
			end
		end
	end
	local client = modules:FindFirstChild("Client")
	if client then
		if not G8.dc then
			local core = client:FindFirstChild("Core")
			local m = core and core:FindFirstChild("DataController")
			if m then
				local ok, mod = pcall(require, m)
				if ok and type(mod) == "table" then G8.dc = mod end
			end
		end
		if not G8.cc then
			local gameF = client:FindFirstChild("Game")
			local m = gameF and gameF:FindFirstChild("CombatController")
			if m then
				local ok, mod = pcall(require, m)
				if ok and type(mod) == "table" and type(mod.SetPunchHeld) == "function" then G8.cc = mod end
			end
		end
	end
	if G8.ccfg and type(G8.ccfg.M1.Startup) == "number" then
		local s = G8.ccfg.M1.Startup + 0.08
		if s < 0.12 then s = 0.12 end
		if s > 0.6 then s = 0.6 end
		G8.startupDelay = s
	end
	G8.ready = (G8.remoteCombat ~= nil and G8.remoteCraft ~= nil and G8.remoteFunnel ~= nil
		and G8.ccfg ~= nil and G8.cdata ~= nil and G8.acfg ~= nil and G8.dc ~= nil and G8.cc ~= nil)
	if G8.ready and not G8.saidReady then
		G8.saidReady = true
		print("[Nyx] G8 módulos ok")
		pcall(G8.bindHits)
	end
	if G8.ccfg and Config.G8Hit.Enabled and not G8.hitApplied then pcall(G8.applyHitbox) end
	return G8.ready
end

-- ── Hitbox expander (CombatConfig.M1.HitboxSize / HitboxOffset) ──────
-- Muta a tabela que o CombatController usa (localHitbox lê HitboxSize e
-- HitboxOffset a cada M1) E o M1Hit leva todos os alvos válidos dentro
-- dessa mesma caixa (ver G8.hitList/G8.extraTargets): o hitbox local do
-- jogo tem um break prematuro no loop de GetPartBoundsInBox, então sem
-- isso a caixa grande quase nunca vira hits.
function G8.applyHitbox()
	if not G8.ccfg or not G8.ccfg.M1 then
		pcall(G8.ensure)
		if not G8.ccfg or not G8.ccfg.M1 then return false end
	end
	local m1 = G8.ccfg.M1
	if G8.hitOrigSize == nil then G8.hitOrigSize = m1.HitboxSize end
	if G8.hitOrigOffset == nil then G8.hitOrigOffset = m1.HitboxOffset end
	local size = math.clamp(tonumber(Config.G8Hit.Size) or 12, 7, 60)
	local off = math.clamp(tonumber(Config.G8Hit.Offset) or 4, 0, 30)
	if Config.G8Hit.Enabled then
		m1.HitboxSize = Vector3.new(size, size, size)
		m1.HitboxOffset = off
		G8.hitApplied = true
		G8.hitReach = string.format("caixa %.0f³ · centro %.1f st à frente · alcance %.1f st", size, off, off + size * 0.5)
	else
		if G8.hitApplied then
			if G8.hitOrigSize ~= nil then m1.HitboxSize = G8.hitOrigSize end
			if G8.hitOrigOffset ~= nil then m1.HitboxOffset = G8.hitOrigOffset end
		end
		G8.hitApplied = false
		G8.hitReach = "hitbox original (7×7×7, offset 3.5)"
	end
	G8.pushUI()
	return true
end

function G8.restoreHitbox()
	local m1 = G8.ccfg and G8.ccfg.M1
	if m1 and G8.hitApplied then
		pcall(function()
			if G8.hitOrigSize ~= nil then m1.HitboxSize = G8.hitOrigSize end
			if G8.hitOrigOffset ~= nil then m1.HitboxOffset = G8.hitOrigOffset end
		end)
	end
	G8.hitApplied = false
end

-- ── Kill aura ────────────────────────────────────────────────────────
function G8.stopHeld()
	if G8.auraHeld and G8.cc then
		pcall(function() G8.cc.SetPunchHeld(false) end)
	end
	G8.auraHeld = false
end

function G8.restoreFace()
	local hum = G8.faceHum
	if hum then
		pcall(function()
			if G8.faceAuto ~= nil and hum.Parent then hum.AutoRotate = G8.faceAuto end
		end)
	end
	G8.faceHum = nil
	G8.faceAuto = nil
end

function G8.targetRoot(model)
	local tr = model:FindFirstChild("HumanoidRootPart")
	if tr then return tr end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if hum and hum.RootPart then return hum.RootPart end
	return model.PrimaryPart
end

function G8.validTarget(model, char, selfInArena)
	if model == char then return nil end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then return nil end
	if model:GetAttribute("Ragdolled") then return nil end
	if model:GetAttribute("Immune") and not model:GetAttribute("Countering") then return nil end
	local plr = Players:GetPlayerFromCharacter(model)
	if plr then
		if plr == LocalPlayer then return nil end
		if not Config.G8Aura.Players then return nil end
		local pvpOnly = true
		if G8.ccfg and G8.ccfg.PvPOnlyInArena == false then pvpOnly = false end
		if pvpOnly then
			if not (selfInArena and plr:GetAttribute("InArena") == true) then return nil end
		end
	end
	return hum
end

function G8.faceTarget(target, root, hum)
	local tr = G8.targetRoot(target)
	if not tr then return end
	local p = root.Position
	local tp = tr.Position
	local dx, dz = tp.X - p.X, tp.Z - p.Z
	if dx * dx + dz * dz < 0.01 then return end
	if G8.faceHum ~= hum then
		G8.restoreFace()
		G8.faceHum = hum
		local okA, cur = pcall(function() return hum.AutoRotate end)
		G8.faceAuto = okA and cur or nil
		pcall(function() hum.AutoRotate = false end)
	end
	local goal = CFrame.lookAt(p, Vector3.new(tp.X, p.Y, tp.Z))
	root.CFrame = root.CFrame:Lerp(goal, 0.5)
end

-- hook (namecall FireServer do remote Combat)
function G8.noteM1(p)
	if type(p) ~= "table" then return end
	G8.lastM1 = { punch = tonumber(p.Punch) or 1, swing = tonumber(p.Swing) or 0 }
	G8.m1N = (G8.m1N or 0) + 1
end

-- alvos extras: lista da kill aura (se ligada) + alvos dentro da caixa do
-- hitbox expander (se ligado), sem duplicar.
function G8.extraTargets()
	local out, seen = {}, {}
	local function add(arr)
		if type(arr) ~= "table" then return end
		for i = 1, #arr do
			local m = arr[i]
			if m ~= nil and m.Parent ~= nil and not seen[m] then
				seen[m] = true
				out[#out + 1] = m
			end
		end
	end
	if Config.G8Aura.Enabled then add(G8.kaList) end
	if Config.G8Hit.Enabled then add(G8.hitList) end
	return out
end

-- completa o M1Hit do jogo com todos os alvos extras (aura + caixa)
function G8.augmentHit(payload)
	if type(payload) ~= "table" then return end
	G8.hitSwing = tonumber(payload.Swing) or payload.Swing
	if not Config.G8Aura.Enabled and not Config.G8Hit.Enabled then return end
	local src = G8.extraTargets()
	if #src == 0 then return end
	local list = payload.Targets
	if type(list) ~= "table" then
		list = {}
		payload.Targets = list
	end
	local added = 0
	for i = 1, #src do
		local m = src[i]
		local found = false
		for j = 1, #list do
			if list[j] == m then found = true; break end
		end
		if not found then
			list[#list + 1] = m
			added = added + 1
		end
	end
	if added > 0 then
		G8.extraN = added
		G8.hitSentN = (G8.hitSentN or 0) + 1
	end
end

-- confirmação do server: evento "Hit" no remote Combat com Attacker == eu
function G8.bindHits()
	if G8.hitConn or not G8.remoteCombat then return end
	local ok, conn = pcall(function()
		return G8.remoteCombat.OnClientEvent:Connect(function(topic, payload)
			if topic ~= "Hit" or type(payload) ~= "table" then return end
			local me = LocalPlayer.Character
			if me ~= nil and payload.Attacker == me then
				G8.hitOkN = (G8.hitOkN or 0) + 1
				G8.lastHitAt = os.clock()
			end
		end)
	end)
	if ok then G8.hitConn = conn end
end

function G8.auraTick(gen)
	if G8.gen ~= gen then return end
	local auraOn = Config.G8Aura.Enabled == true
	local hitOn = Config.G8Hit.Enabled == true
	if not auraOn and not hitOn then return end
	local now = os.clock()
	local char = LocalPlayer.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not char or not hum or hum.Health <= 0 or not root then
		if G8.auraHeld then G8.stopHeld() end
		if #G8.kaList > 0 then G8.kaList = {} end
		if #G8.hitList > 0 then G8.hitList = {} end
		G8.kaTarget = nil
		G8.restoreFace()
		return
	end
	if not auraOn then
		if G8.auraHeld then G8.stopHeld() end
		if #G8.kaList > 0 then G8.kaList = {} end
		G8.kaTarget = nil
		G8.restoreFace()
		if G8.kaStatus ~= "kill aura desligada" then G8.sayAura("kill aura desligada") end
	end

	-- caixa do hitbox expander (mesma conta do localHitbox: root * -Offset,
	-- cubo Size×Size×Size)
	local half, hoff, boxCF = 0, 0, nil
	if hitOn then
		local size = math.clamp(tonumber(Config.G8Hit.Size) or 12, 7, 60)
		half = size * 0.5
		hoff = math.clamp(tonumber(Config.G8Hit.Offset) or 4, 0, 30)
		boxCF = root.CFrame * CFrame.new(0, 0, -hoff)
	end

	-- fallback do M1Hit: se o último M1 não gerou M1Hit do jogo (hitbox
	-- local vazia), manda um com os alvos extras depois do Startup.
	local lm = G8.lastM1
	if lm and lm.swing ~= G8.m1Swing then
		G8.m1Swing = lm.swing
		G8.fbAt = now
		G8.fbPunch = lm.punch
	end
	if G8.fbAt > 0 and now - G8.fbAt >= G8.startupDelay then
		local sw = G8.m1Swing
		G8.fbAt = 0
		local extra = G8.extraTargets()
		if sw >= 0 and G8.hitSwing ~= sw and #extra > 0 then
			local targets = {}
			for i = 1, #extra do targets[i] = extra[i] end
			local punch = G8.fbPunch
			pcall(function()
				G8.remoteCombat:FireServer("M1Hit", { Targets = targets, Punch = punch, Swing = sw })
			end)
			G8.hitSwing = sw
			G8.hitSentN = (G8.hitSentN or 0) + 1
			G8.extraN = #targets
		end
	end

	-- varre alvos válidos (mesma regra do canPunch do jogo)
	local range = math.clamp(tonumber(Config.G8Aura.Range) or 14, 6, 60)
	local selfInArena = LocalPlayer:GetAttribute("InArena") == true
	local seen = {}
	local list, hitList, best, bestD = {}, {}, nil, range + 1
	local function consider(model)
		if seen[model] then return end
		seen[model] = true
		if not G8.validTarget(model, char, selfInArena) then return end
		local tr = G8.targetRoot(model)
		if not tr then return end
		local q = tr.Position
		if auraOn then
			local p = root.Position
			local dx, dy, dz = q.X - p.X, q.Y - p.Y, q.Z - p.Z
			local d = math.sqrt(dx * dx + dy * dy + dz * dz)
			if d <= range then
				list[#list + 1] = model
				if d < bestD then bestD = d; best = model end
			end
		end
		if boxCF then
			local lp = boxCF:PointToObjectSpace(q)
			if math.abs(lp.X) <= half and math.abs(lp.Y) <= half and math.abs(lp.Z) <= half then
				hitList[#hitList + 1] = model
			end
		end
	end
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= LocalPlayer then
			local c = plr.Character
			if c and c.Parent then consider(c) end
		end
	end
	local gameF = Workspace:FindFirstChild("Game")
	if gameF then
		for _, cname in ipairs({ "NPCFighters", "CombatDummies", "TrainingDummies" }) do
			local f = gameF:FindFirstChild(cname)
			if f then
				for _, ch in ipairs(f:GetChildren()) do
					if ch:IsA("Model") then
						consider(ch)
					elseif ch:IsA("Folder") then
						for _, sub in ipairs(ch:GetChildren()) do
							if sub:IsA("Model") then consider(sub) end
						end
					end
				end
			end
		end
	end
	G8.kaList = list
	G8.hitList = hitList
	G8.kaTarget = best
	if auraOn and best then
		if Config.G8Aura.Face then
			pcall(G8.faceTarget, best, root, hum)
		else
			G8.restoreFace()
		end
		if G8.cc then
			local okCall = pcall(function() G8.cc.SetPunchHeld(true) end)
			if okCall then
				G8.auraHeld = true
				G8.punchN = (G8.punchN or 0) + 1
			end
		end
	else
		if G8.auraHeld then G8.stopHeld() end
		if auraOn then G8.restoreFace() end
	end
	if now - G8.lastSayAt >= 0.25 then
		G8.lastSayAt = now
		if auraOn then
			local msg
			if best then
				local nm = best.Name
				local plr = Players:GetPlayerFromCharacter(best)
				if plr then nm = plr.DisplayName .. " (@" .. plr.Name .. ")" end
				msg = string.format("alvo: %s · %d no alcance (%.1f st) · extras %d · hits %d",
					nm, #list, bestD, G8.extraN or 0, G8.hitOkN or 0)
			else
				msg = string.format("sem alvo no alcance · M1 %d · M1Hit %d · hits %d",
					G8.m1N or 0, G8.hitSentN or 0, G8.hitOkN or 0)
			end
			if msg ~= G8.kaStatus then G8.sayAura(msg) end
		end
		if hitOn then
			local msg = string.format("caixa: %d alvo(s) até %.1f st · M1Hit %d · hits %d",
				#hitList, hoff + half, G8.hitSentN or 0, G8.hitOkN or 0)
			if msg ~= G8.hitStatus then G8.sayHit(msg) end
		end
	end
end

function G8.cleanupAura()
	G8.stopHeld()
	G8.kaList = {}
	G8.hitList = {}
	G8.kaTarget = nil
	G8.restoreFace()
	G8.fbAt = 0
	G8.sayAura("kill aura desligada")
	G8.sayHit("hitbox desligada")
end

function G8.auraLoop(gen)
	while G8.gen == gen and (Config.G8Aura.Enabled or Config.G8Hit.Enabled) do
		if not G8.ensure() then
			G8.stopHeld()
			G8.kaList = {}
			G8.hitList = {}
			G8.restoreFace()
			G8.sayAura("faltando: " .. G8.missing())
			task.wait(0.5)
		else
			local ok, err = pcall(G8.auraTick, gen)
			if not ok then
				G8.tickErr = G8.tickErr + 1
				if G8.tickErr == 1 then print("[Nyx] G8 aura tick erro: " .. tostring(err)) end
				if G8.tickErr >= 30 then error("aura tick falhando: " .. tostring(err)) end
				task.wait(0.1)
			else
				G8.tickErr = 0
				RunService.Heartbeat:Wait()
			end
		end
	end
	if G8.gen == gen then G8.cleanupAura() end
end

function G8.auraStart()
	if G8.auraRunning then return end
	G8.gen = G8.gen + 1
	local gen = G8.gen
	G8.auraRunning = true
	if G8.lastM1 then G8.m1Swing = G8.lastM1.swing else G8.m1Swing = -1 end
	G8.fbAt = 0
	G8.hitSwing = -1
	G8.tickErr = 0
	G8.punchN, G8.extraN, G8.hitSentN, G8.hitOkN = 0, 0, 0, 0
	G8.sayAura("iniciando kill aura...")
	if Config.G8Hit.Enabled then G8.sayHit("hitbox expandido ligado") end
	task.spawn(function()
		local ok, err = pcall(G8.auraLoop, gen)
		if G8.gen == gen then G8.auraRunning = false end
		if not ok then
			print("[Nyx] G8 aura erro: " .. tostring(err))
			Config.G8Aura.Enabled = false
			Config.G8Hit.Enabled = false
			if G8.ui and G8.ui.auraToggle then pcall(function() G8.ui.auraToggle.Set(false) end) end
			if G8.ui and G8.ui.hitToggle then pcall(function() G8.ui.hitToggle.Set(false) end) end
			pcall(G8.restoreHitbox)
			pcall(G8.cleanupAura)
			G8.sayAura("erro: " .. tostring(err))
		end
	end)
end

function G8.auraStop()
	G8.gen = G8.gen + 1
	G8.auraRunning = false
	G8.cleanupAura()
end

-- liga/desliga o loop conforme aura e/ou hitbox expander
function G8.sync()
	local want = Config.G8Aura.Enabled == true or Config.G8Hit.Enabled == true
	if want then
		if not G8.auraRunning then pcall(G8.auraStart) end
	elseif G8.auraRunning then
		pcall(G8.auraStop)
	end
end

-- ── Auto craft ───────────────────────────────────────────────────────
-- Poder = dano por golpe (campos *Damage, ticks/strikes repetidos, bônus
-- de área) + dano/cooldown + utilidade (cura, controle, imunidade, etc).
-- É uma heurística sobre o AbilityConfig; fica em cache por id.
function G8.score(id)
	local cached = G8.scoreCache[id]
	if cached ~= nil then return cached end
	local ab = G8.acfg and G8.acfg.Abilities and G8.acfg.Abilities[id]
	if type(ab) ~= "table" then
		G8.scoreCache[id] = 0
		return 0
	end
	local function num(v)
		if type(v) == "number" then return v end
		return 0
	end
	local repKeys = { "Strikes", "Swings", "Spins", "Hits", "Stabs", "Swords", "Beams", "Bounces", "Bolts", "Pulses", "Folds", "Pillars", "Rocks", "Shards", "Pellets", "Bombs", "Mines", "Walls", "Rings", "Arcs", "Rips", "Cuts", "Jumps" }
	local skipDmg = { TickDamage = true, DamageEvery = true, PerDamage = true, MissDamage = true, SelfDamage = true, BonusDamage = true, MaxDamage = true, MinDamage = true }
	local condDmg = { CounterDamage = true, FlashDamage = true, MarkDamage = true, EndDamage = true, FinaleDamage = true, ArriveDamage = true, ReturnDamage = true, SecondDamage = true, GreatDamage = true, OpenDamage = true, BackDamage = true, FarDamage = true, EnterDamage = true, BreakDamage = true, CrackDamage = true, LingerDamage = true, PoolDamage = true, ChargeDamage = true, DetonateDamage = true }
	local mult = 1
	for i = 1, #repKeys do
		local n = num(ab[repKeys[i]])
		if n >= 2 then
			if n > 10 then n = 10 end
			mult = n
			break
		end
	end
	local dur = num(ab.Duration)
	if dur <= 0 then dur = num(ab.CastTime) end
	local function reps(iv)
		if iv <= 0 or dur <= 0 then return 1 end
		local r = math.floor(dur / iv + 0.5)
		if r < 1 then r = 1 end
		if r > 12 then r = 12 end
		return r
	end
	local main = num(ab.Damage)
	local tickDmg = num(ab.TickDamage)
	local dmg = 0
	if tickDmg > 0 then
		local iv = num(ab.TickInterval)
		if iv <= 0 then iv = num(ab.Tick) end
		if iv <= 0 then iv = num(ab.Every) end
		dmg = dmg + tickDmg * reps(iv) + main * mult
	elseif main > 0 then
		local iv = num(ab.Tick)
		if iv <= 0 then iv = num(ab.Interval) end
		if iv > 0 and num(ab.Duration) > 0 then
			dmg = dmg + main * reps(iv)
		else
			dmg = dmg + main * mult
		end
		local ev = num(ab.Every)
		if ev > 0 and num(ab.SlashDamage) > 0 then
			dmg = dmg + num(ab.SlashDamage) * reps(ev)
		end
	end
	dmg = dmg + num(ab.BurnDamage) * math.max(1, math.min(num(ab.BurnTicks) > 0 and num(ab.BurnTicks) or 3, 10))
	if num(ab.MaxDamage) > 0 or num(ab.MinDamage) > 0 then
		dmg = dmg + (num(ab.MaxDamage) + num(ab.MinDamage)) / 2
	end
	for k, v in pairs(ab) do
		if type(v) == "number" and k ~= "Damage" and string.sub(k, -6) == "Damage" and not skipDmg[k] then
			if condDmg[k] then dmg = dmg + v * 0.5 else dmg = dmg + v end
		end
	end
	local aoeKeys = { "Radius", "SplashRadius", "BlastRadius", "BurstRadius", "BreakRadius", "HitRadius", "TouchRadius", "WaveRadius", "SmashRadius", "PillarRadius", "CrushReach" }
	for i = 1, #aoeKeys do
		if num(ab[aoeKeys[i]]) > 0 then
			dmg = dmg * 1.15
			break
		end
	end
	local util = 0
	util = util + num(ab.Heal) * 0.8
	if num(ab.Revive) > 0 then util = util + 30 end
	util = util + (num(ab.Immunity) + num(ab.Immune)) * 2.5
	util = util + (num(ab.Freeze) + num(ab.Root) + num(ab.Silence) + num(ab.Stagger) + num(ab.Confuse) + num(ab.Blind) + num(ab.Fear)) * 4
	util = util + math.min(num(ab.Ragdoll) * 4, 8)
	if num(ab.Slow) > 0 then util = util + 4 end
	if num(ab.Reflect) > 0 then util = util + 10 end
	if num(ab.Invisible) > 0 then util = util + 6 end
	if num(ab.LiftOff) > 0 or num(ab.FlyTime) > 0 or num(ab.GlideTime) > 0 then util = util + 6 end
	if num(ab.WalkSpeed) > 0 and num(ab.Range) <= 0 then util = util + 3 end
	if num(ab.Range) > 40 then util = util + 3 end
	local cd = num(ab.Cooldown)
	if cd <= 0 then cd = 10 end
	if cd < 4 then cd = 4 end
	if cd > 25 then cd = 25 end
	local total = dmg / cd + dmg * 0.35 + util * 0.6
	G8.scoreCache[id] = total
	return total
end

function G8.candidates()
	local data = G8.cdata
	local dc = G8.dc
	if not data or not dc then return {} end
	local prof = dc.Data
	if type(prof) ~= "table" then return {} end
	local owned = {}
	local fund = prof.owned_fundamentals
	if type(fund) == "table" then
		for i = 1, #fund do owned[fund[i]] = true end
	end
	local crafted = {}
	local cr = prof.crafted_abilities
	if type(cr) == "table" then
		for i = 1, #cr do crafted[cr[i]] = true end
	end
	for id in pairs(G8.craftedLocal) do crafted[id] = true end
	local now = os.clock()
	local list = {}
	for i = 1, #data.Recipes do
		local r = data.Recipes[i]
		local parts = r.Parts
		local ok = type(parts) == "table" and #parts > 0 and not crafted[r.Id] and now >= (G8.badUntil[r.Id] or 0)
		if ok then
			for j = 1, #parts do
				if not owned[parts[j]] then ok = false; break end
			end
		end
		if ok then
			list[#list + 1] = { Id = r.Id, Name = r.Name or r.Id, Parts = parts, Score = G8.score(r.Id) }
		end
	end
	table.sort(list, function(a, b)
		if a.Score == b.Score then return a.Id < b.Id end
		return a.Score > b.Score
	end)
	return list
end

function G8.nextText(list)
	if not list or #list == 0 then return "sem receitas novas com seus fundamentais" end
	local c = list[1]
	return string.format("próxima: %s (%s) · poder %.1f · %d possíveis", tostring(c.Name), table.concat(c.Parts, "+"), c.Score, #list)
end

function G8.refreshCraftUI()
	local dc = G8.dc
	if not dc or not dc.IsLoaded then return end
	if not G8.ensure() then
		G8.craftNext = "faltando: " .. G8.missing()
		G8.pushUI()
		return
	end
	G8.craftNext = G8.nextText(G8.candidates())
	G8.pushUI()
end

-- ("Crafting","Craft",id) com o mesmo retry do CraftingInterface (4x, 1.1s no slow_down)
function G8.craftOne(gen, cand, needEnabled)
	local crafting = G8.remoteCraft
	local funnel = G8.remoteFunnel
	if not crafting or not funnel then return false, "notready" end
	if LocalPlayer:GetAttribute("InArena") == true then return false, "arena" end
	local function cancelled()
		if G8.cgen ~= gen then return true end
		if needEnabled and not Config.G8Craft.Enabled then return true end
		return false
	end
	pcall(function() funnel:FireServer("Crafting", true) end)
	local why = nil
	for i = 1, 4 do
		-- BridgeKet: RemoteFunction único → ("bridge", "topico", ...)
		local ok, resp = pcall(function() return crafting:InvokeServer("Crafting", "Craft", cand.Id) end)
		if ok and type(resp) == "table" and resp.Ok == true then
			pcall(function() funnel:FireServer("Crafting", false) end)
			return true
		end
		if ok and type(resp) == "table" then
			why = resp.Reason or "recusado"
		elseif ok then
			why = "resposta " .. tostring(resp)
		else
			why = tostring(resp)
		end
		if why ~= "slow_down" or i == 4 then break end
		task.wait(1.1)
		if cancelled() then break end
	end
	pcall(function() funnel:FireServer("Crafting", false) end)
	if cancelled() then return false, "cancel" end
	return false, why or "recusado"
end

-- mantém as 3 melhores no hotbar (usa SetLoadout)
function G8.equipBest(id, sc)
	local dc = G8.dc
	if not dc or not G8.remoteCraft then return false end
	local prof = dc.Data
	if type(prof) ~= "table" then return false end
	if type(sc) ~= "number" then sc = G8.score(id) end
	local function norm(t)
		local out = { "", "", "" }
		if type(t) == "table" then
			for i = 1, 3 do
				if type(t[i]) == "string" and t[i] ~= "" then out[i] = t[i] end
			end
		end
		return out
	end
	local server = norm(prof.hotbar)
	if G8.hb == nil then G8.hb = { server[1], server[2], server[3] } end
	-- servidor já refletiu o último SetLoadout? então ressincroniza
	if G8.hbLast then
		local caugth = false
		for i = 1, 3 do
			if server[i] == G8.hbLast then caugth = true end
		end
		if caugth then
			G8.hb[1], G8.hb[2], G8.hb[3] = server[1], server[2], server[3]
		end
	end
	local slots = { G8.hb[1] or "", G8.hb[2] or "", G8.hb[3] or "" }
	for i = 1, 3 do
		if slots[i] == id then return true end
	end
	local pos = nil
	for i = 1, 3 do
		if slots[i] == "" then pos = i; break end
	end
	if not pos then
		local low, lowS = nil, nil
		for i = 1, 3 do
			local s = G8.score(slots[i])
			if lowS == nil or s < lowS then lowS = s; low = i end
		end
		if low and sc > lowS + 0.01 then pos = low end
	end
	if not pos then return false end
	local old = { slots[1], slots[2], slots[3] }
	slots[pos] = id
	local ok, resp = pcall(function()
		return G8.remoteCraft:InvokeServer("Crafting", "SetLoadout", { slots[1], slots[2], slots[3] })
	end)
	if ok then
		G8.hb = { slots[1], slots[2], slots[3] }
		G8.hbLast = id
		G8.logCraft(string.format("hotbar %d = %s (poder %.1f)", pos, G8.abilityName(id), sc))
		return true
	end
	G8.hb = { old[1], old[2], old[3] }
	G8.logCraft("SetLoadout falhou: " .. tostring(resp))
	return false
end

function G8.shortWhy(why)
	if why == "arena" then return "não dá pra craftar na arena — saia da arena" end
	if why == "notready" then return "módulos do jogo ainda não carregaram" end
	if why == "cancel" then return "cancelado" end
	if why == nil then return "recusado" end
	return tostring(why)
end

function G8.craftRun(gen)
	G8.sayCraft("auto craft ligado", G8.craftNext)
	while G8.cgen == gen and Config.G8Craft.Enabled do
		if not G8.ensure() then
			G8.sayCraft("faltando: " .. G8.missing(), "")
			task.wait(0.5)
		elseif not G8.dc.IsLoaded then
			G8.sayCraft("aguardando dados do perfil...", "")
			task.wait(0.5)
		else
			local list = G8.candidates()
			if #list == 0 then
				local n = 0
				if type(G8.dc.Data) == "table" and type(G8.dc.Data.crafted_abilities) == "table" then
					n = #G8.dc.Data.crafted_abilities
				end
				G8.sayCraft(string.format("nada novo pra craftar (%d craftadas) — aguardando...", n), G8.nextText(list))
				task.wait(2)
				G8.idleN = G8.idleN + 1
			else
				G8.idleN = 0
				local cand = list[1]
				local pname = table.concat(cand.Parts, "+")
				G8.sayCraft(string.format("craftando %s (%s)...", tostring(cand.Name), pname), G8.nextText(list))
				print(string.format("[Nyx] G8 craft %s (%s) poder=%.1f", cand.Id, pname, cand.Score))
				local ok, why = G8.craftOne(gen, cand, true)
				if G8.cgen ~= gen then break end
				if ok then
					G8.craftedLocal[cand.Id] = true
					G8.badUntil[cand.Id] = nil
					G8.craftDone = G8.craftDone + 1
					G8.logCraft(string.format("ok: %s (poder %.1f)", tostring(cand.Name), cand.Score))
					G8.sayCraft(string.format("craftada: %s", tostring(cand.Name)))
					if Config.G8Craft.Equip then pcall(G8.equipBest, cand.Id, cand.Score) end
					task.wait(0.25)
					G8.craftNext = G8.nextText(G8.candidates())
					G8.pushUI()
					local delay = math.clamp(tonumber(Config.G8Craft.Delay) or 1.6, 1.2, 5)
					local wake = os.clock() + delay
					while G8.cgen == gen and Config.G8Craft.Enabled and os.clock() < wake do
						local rem = wake - os.clock()
						if rem > 0.05 then rem = 0.05 end
						task.wait(rem)
					end
				elseif why == "arena" or why == "notready" then
					G8.sayCraft(G8.shortWhy(why), G8.nextText(list))
					task.wait(2)
				elseif why == "cancel" then
					break
				else
					G8.badUntil[cand.Id] = os.clock() + 45
					G8.logCraft(string.format("falhou: %s (%s)", tostring(cand.Name), tostring(why)))
					G8.sayCraft(string.format("craft recusado: %s (%s)", tostring(cand.Name), tostring(why)), G8.nextText(G8.candidates()))
					task.wait(1.5)
				end
			end
		end
	end
end

function G8.craftStart()
	if G8.craftRunning then return end
	G8.cgen = G8.cgen + 1
	local gen = G8.cgen
	G8.craftRunning = true
	G8.idleN = 0
	G8.hb = nil
	G8.hbLast = nil
	G8.sayCraft("auto craft ligado", G8.craftNext)
	task.spawn(function()
		local ok, err = pcall(G8.craftRun, gen)
		if G8.cgen == gen then G8.craftRunning = false end
		if not ok then
			print("[Nyx] G8 craft erro: " .. tostring(err))
			Config.G8Craft.Enabled = false
			if G8.ui and G8.ui.craftToggle then pcall(function() G8.ui.craftToggle.Set(false) end) end
			G8.logCraft("erro: " .. tostring(err))
		end
	end)
end

function G8.craftStop()
	G8.cgen = G8.cgen + 1
	G8.craftRunning = false
	G8.sayCraft("auto craft desligado")
end

-- botão "Craftar a melhor agora": uma receita só (sem ligar o auto)
function G8.craftBest()
	if G8.craftRunning then
		G8.sayCraft("auto craft já está rodando")
		return
	end
	G8.cgen = G8.cgen + 1
	local gen = G8.cgen
	G8.hb = nil
	G8.hbLast = nil
	task.spawn(function()
		local ok, err = pcall(function()
			G8.sayCraft("procurando a melhor...", G8.craftNext)
			if not G8.ensure() then
				G8.sayCraft("faltando: " .. G8.missing())
				return
			end
			local dc = G8.dc
			local waited = 0
			while not dc.IsLoaded and waited < 8 and G8.cgen == gen do
				G8.sayCraft("aguardando dados do perfil...")
				task.wait(0.5)
				waited = waited + 0.5
			end
			if G8.cgen ~= gen then return end
			if not dc.IsLoaded then
				G8.sayCraft("perfil não carregou — tenta de novo")
				return
			end
			local list = G8.candidates()
			if #list == 0 then
				G8.sayCraft("nada novo pra craftar", G8.nextText(list))
				return
			end
			local cand = list[1]
			local pname = table.concat(cand.Parts, "+")
			G8.sayCraft(string.format("craftando %s (%s)...", tostring(cand.Name), pname), G8.nextText(list))
			local okc, why = G8.craftOne(gen, cand, false)
			if G8.cgen ~= gen then return end
			if okc then
				G8.craftedLocal[cand.Id] = true
				G8.craftDone = G8.craftDone + 1
				G8.logCraft(string.format("ok: %s (poder %.1f)", tostring(cand.Name), cand.Score))
				if Config.G8Craft.Equip then pcall(G8.equipBest, cand.Id, cand.Score) end
				task.wait(0.25)
				G8.sayCraft(string.format("craftada: %s", tostring(cand.Name)), G8.nextText(G8.candidates()))
			elseif why == "cancel" then
				G8.sayCraft("cancelado")
			else
				if why ~= "arena" and why ~= "notready" then
					G8.badUntil[cand.Id] = os.clock() + 45
				end
				G8.logCraft(string.format("falhou: %s (%s)", tostring(cand.Name), tostring(why)))
				G8.sayCraft(G8.shortWhy(why), G8.nextText(G8.candidates()))
			end
		end)
		if not ok then
			print("[Nyx] G8 craft erro: " .. tostring(err))
			G8.logCraft("erro: " .. tostring(err))
		end
	end)
end

function G8.boot()
	pcall(G8.ensure)
	pcall(G8.bindHits)
	if Config.G8Hit.Enabled then pcall(G8.applyHitbox) end
	if Config.G8Aura.Enabled or Config.G8Hit.Enabled then pcall(G8.auraStart) end
	if Config.G8Craft.Enabled then pcall(G8.craftStart) end
end

function G8.shutdown()
	G8.gen = G8.gen + 1
	G8.auraRunning = false
	pcall(G8.cleanupAura)
	G8.cgen = G8.cgen + 1
	G8.craftRunning = false
	pcall(G8.restoreHitbox)
	if G8.hitConn then pcall(function() G8.hitConn:Disconnect() end) end
	G8.hitConn = nil
	G8.ui = nil
end

--───────────────────────────── JOGO 9 · ADAGAS ─────────────────────
local G9 = {
	ready = false, saidReady = false, tryAt = -10,
	cfg = nil, remoteThrow = nil, remoteTp = nil, remoteStick = nil,
	stickConn = nil,
	gen = 0, running = false,
	attackStatus = "auto attack desligado", hitStatus = "hitbox desligada",
	ui = nil,
	aimTarget = nil, pickPart = nil, pickDist = 0, pickAngle = 0,
	lastToken = nil, lastThrowAt = 0, lastCallAt = 0,
	throwN = 0, hitN = 0, failN = 0, tpN = 0, redirN = 0,
	lastHitAt = 0, lastFailAt = 0, stuckTarget = nil, tpPending = false,
	rawUsed = false, rawTok = 0, lastAim = nil, lastSayAt = 0,
	cfgApplied = false, cfgRadius = nil, cfgOrig = nil,
	baseRadius = nil, baseCrowRadius = nil,
	lastTpFireAt = 0,
}

function G9.pushUI()
	local ui = G9.ui
	if not ui then return end
	pcall(function()
		if ui.attackStatus and ui.attackStatus.Parent then ui.attackStatus.Text = G9.attackStatus end
		if ui.hitStatus and ui.hitStatus.Parent then ui.hitStatus.Text = G9.hitStatus end
	end)
end

function G9.missing()
	local t = {}
	if not G9.remoteThrow then t[#t + 1] = "DaggerThrowEvent" end
	if not G9.remoteTp then t[#t + 1] = "DaggerTeleportEvent" end
	if not G9.remoteStick then t[#t + 1] = "DaggerStickEvent" end
	if not G9.cfg then t[#t + 1] = "Config" end
	if #t == 0 then return "módulos do jogo ainda carregando" end
	return table.concat(t, ", ")
end

-- Acha remotes e o Config (ReplicatedStorage.DaggerModules.Config, o mesmo
-- módulo que o DaggerTeleport requer — mutar a tabela afeta o jogo).
function G9.ensure()
	if G9.ready then
		if G9.remoteThrow and G9.remoteThrow.Parent and G9.remoteTp and G9.remoteTp.Parent
			and G9.remoteStick and G9.remoteStick.Parent and G9.cfg then
			if not G9.stickConn then pcall(G9.bindStick) end
			return true
		end
		G9.ready = false
	end
	local now = os.clock()
	if now - G9.tryAt < 0.5 then return false end
	G9.tryAt = now
	if not G9.remoteThrow or not G9.remoteThrow.Parent then
		local r = ReplicatedStorage:FindFirstChild("DaggerThrowEvent")
		if r and r:IsA("RemoteEvent") then G9.remoteThrow = r end
	end
	if not G9.remoteTp or not G9.remoteTp.Parent then
		local r = ReplicatedStorage:FindFirstChild("DaggerTeleportEvent")
		if r and r:IsA("RemoteEvent") then G9.remoteTp = r end
	end
	if not G9.remoteStick or not G9.remoteStick.Parent then
		local r = ReplicatedStorage:FindFirstChild("DaggerStickEvent")
		if r and r:IsA("RemoteEvent") then G9.remoteStick = r end
	end
	if not G9.cfg then
		local dm = ReplicatedStorage:FindFirstChild("DaggerModules")
		local m = dm and dm:FindFirstChild("Config")
		if m then
			local ok, mod = pcall(require, m)
			if ok and type(mod) == "table" then G9.cfg = mod end
		end
	end
	G9.ready = (G9.remoteThrow ~= nil and G9.remoteTp ~= nil and G9.remoteStick ~= nil and G9.cfg ~= nil)
	if G9.ready and not G9.saidReady then
		G9.saidReady = true
		print("[Nyx] G9 módulos ok")
	end
	if G9.ready and not G9.stickConn then pcall(G9.bindStick) end
	if G9.cfg then pcall(G9.applyHitConfig) end
	return G9.ready
end

-- DaggerStickEvent chega pro thrower: "hit" (windup, nome, alvo, token) =
-- server aceitou o claim e a adaga grudou; "claimfail" (token) = recusou.
function G9.bindStick()
	if G9.stickConn or not G9.remoteStick then return end
	G9.stickConn = G9.remoteStick.OnClientEvent:Connect(function(kind, a, b, c, d)
		pcall(G9.onStick, kind, a, b, c, d)
	end)
end

function G9.onStick(kind, a, b, c, d)
	if kind == "hit" then
		if type(d) == "number" and G9.lastToken ~= nil and d ~= G9.lastToken then return end
		G9.hitN = G9.hitN + 1
		G9.lastHitAt = os.clock()
		G9.stuckTarget = c
		if Config.G9Attack.Enabled and Config.G9Attack.Teleport ~= false then
			G9.tpPending = true
		end
	elseif kind == "claimfail" then
		if type(a) == "number" and G9.lastToken ~= nil and a ~= G9.lastToken then return end
		G9.failN = G9.failN + 1
		G9.lastFailAt = os.clock()
	end
end

-- ── alvos (mesma regra do throwTargets/clientAimAssist do jogo) ───────
function G9.immune(model, pl, nowSrv)
	if model:GetAttribute("Hibernating") then return true end
	local a = model:GetAttribute("ImmuneUntil")
	if type(a) == "number" and nowSrv < a then return true end
	local sh = model:GetAttribute("DaggerShieldUntil")
	if type(sh) == "number" and nowSrv < sh then return true end
	if pl then
		local pb = pl:GetAttribute("ParryBlockUntil")
		if type(pb) == "number" and nowSrv < pb then return true end
	end
	return false
end

function G9.targets()
	local out = {}
	local lp = LocalPlayer
	local myChar = lp.Character
	local matchId = lp:GetAttribute("MatchId") or lp:GetAttribute("TrainId")
	local myTeam = lp:GetAttribute("MatchTeam")
	local nowSrv = Workspace:GetServerTimeNow()
	local function enemyOf(inst)
		local tid = inst:GetAttribute("MatchId") or inst:GetAttribute("TrainId")
		if tid ~= matchId then return false end
		if matchId == nil then return true end
		local tt = inst:GetAttribute("MatchTeam")
		if tt ~= nil and myTeam ~= nil then return tt ~= myTeam end
		return true
	end
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= lp then
			local ch = p.Character
			if ch and ch ~= myChar then
				local hum = ch:FindFirstChildOfClass("Humanoid")
				local hp = ch:GetAttribute("BattleHP")
				local phase = ch:GetAttribute("PhaseUntil")
				if hum and hum.Health > 0 and (hp == nil or hp > 0)
					and p:GetAttribute("DownAt") == nil and not p:GetAttribute("Eliminated")
					and not (type(phase) == "number" and nowSrv < phase)
					and enemyOf(p) and not G9.immune(ch, p, nowSrv) then
					out[#out + 1] = ch
				end
			end
		end
	end
	local bots = Workspace:FindFirstChild("Bots")
	if bots then
		for _, b in ipairs(bots:GetChildren()) do
			local hum = b:FindFirstChildOfClass("Humanoid")
			local phase = b:GetAttribute("PhaseUntil")
			if b:GetAttribute("IsBot") and not b:GetAttribute("BotDown") and not b:GetAttribute("Eliminated")
				and not (type(phase) == "number" and nowSrv < phase)
				and hum and hum.Health > 0 and enemyOf(b) and not G9.immune(b, nil, nowSrv) then
				out[#out + 1] = b
			end
		end
	end
	return out
end

-- partes de mira do jogo (Config.aimPartsOf; CrowMorph usa outros nomes)
function G9.aimParts(model)
	local out = {}
	if not model then return out end
	local names = { "Head", "HumanoidRootPart", "Torso", "UpperTorso" }
	local root = model
	if model:GetAttribute("CrowMorph") == true then
		local crow = model:FindFirstChild("__CrowMorph")
		if crow then
			names = { "Body", "Chest", "Head" }
			root = crow
		end
	end
	for _, n in ipairs(names) do
		local p = root:FindFirstChild(n)
		if p and p:IsA("BasePart") then out[#out + 1] = p end
	end
	return out
end

function G9.aimPart(model)
	local parts = G9.aimParts(model)
	return parts[1]
end

-- parte mais perto da linha da câmera (igual o loop do clientAimAssist)
function G9.bestPart(model, camPos, look)
	local best, bestLat, bestAlong, bestDist = nil, math.huge, 0, 0
	for _, p in ipairs(G9.aimParts(model)) do
		local rel = p.Position - camPos
		local along = rel:Dot(look)
		if along > 1 then
			local lat = (rel - look * along).Magnitude
			if lat < bestLat then
				best, bestLat, bestAlong, bestDist = p, lat, along, rel.Magnitude
			end
		end
	end
	return best, bestLat, bestAlong, bestDist
end

function G9.losClear(fromPos, toPos, targetChar)
	local filt = { LocalPlayer.Character, targetChar }
	local dv = Workspace:FindFirstChild("__DaggerVisual")
	if dv then filt[#filt + 1] = dv end
	for _, ch in ipairs(Workspace:GetChildren()) do
		if string.sub(ch.Name, 1, 12) == "ThrownDagger" then filt[#filt + 1] = ch end
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = filt
	params.IgnoreWater = true
	return Workspace:Raycast(fromPos, toPos - fromPos, params) == nil
end

-- mode "auto": FOV (graus, metade pro cada lado) + Range do G9Attack.
-- mode "magnet": alvo dentro do raio em studs ao redor da linha da câmera.
function G9.bestTarget(mode)
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local camCF = cam.CFrame
	local camPos = camCF.Position
	local look = camCF.LookVector
	local maxRange, radius, maxAng, useWalls
	if mode == "magnet" then
		maxRange = 500
		radius = math.clamp(tonumber(Config.G9Hit.Radius) or 12, 1, 60)
		useWalls = not (Config.G9Hit.IgnoreWalls == true)
	else
		maxRange = math.clamp(tonumber(Config.G9Attack.Range) or 300, 30, 500)
		maxAng = math.rad(math.clamp(tonumber(Config.G9Attack.FOV) or 60, 5, 180) * 0.5)
		useWalls = (Config.G9Attack.Wall ~= false)
	end
	local best, bestScore, bestPart, bestDist, bestAng = nil, math.huge, nil, 0, 0
	local okList, list = pcall(G9.targets)
	if not okList then list = {} end
	for _, model in ipairs(list) do
		local part, lat, along, dist = G9.bestPart(model, camPos, look)
		if part and dist <= maxRange then
			local ang = math.atan(lat / along)
			local ok = false
			if mode == "magnet" then
				ok = (lat <= radius)
			else
				-- dentro do FOV ou colado no jogador (≤ 30 st): depois do
				-- teleporte a câmera não gira e o alvo fica do lado
				ok = (ang <= maxAng) or (dist <= 30)
			end
			if ok and lat < bestScore and (not useWalls or G9.losClear(camPos, part.Position, model)) then
				best, bestScore, bestPart, bestDist, bestAng = model, lat, part, dist, math.deg(ang)
			end
		end
	end
	if best then
		G9.pickPart = bestPart
		G9.pickDist = bestDist
		G9.pickAngle = bestAng
	end
	return best, bestDist, bestAng
end

-- hash do claim (predictThrow: "p|<ModelName>" ou "x", djb2 mod 16777213)
function G9.sgHash(model)
	local base = model and ("p|" .. tostring(model.Name)) or "x"
	local h = 5381
	for i = 1, #base do
		h = (h * 33 + string.byte(base, i)) % 16777213
	end
	return h
end

-- raio de acerto original do jogo (hitRadiusFor/crowHitRadiusFor de antes
-- de a gente mutar o Config no ímã). Vai no claim.pos como o predictThrow.
function G9.baseRadiusFor(model)
	local cfg = G9.cfg
	local crow = model and model:GetAttribute("CrowMorph") == true and model:FindFirstChild("__CrowMorph") ~= nil
	if crow then
		if type(G9.baseCrowRadius) == "number" then return G9.baseCrowRadius end
		if cfg and type(cfg.crowHitRadiusFor) == "function" then
			local ok, v = pcall(cfg.crowHitRadiusFor, LocalPlayer)
			if ok and type(v) == "number" then return v end
		end
		return 3.6
	end
	if type(G9.baseRadius) == "number" then return G9.baseRadius end
	if cfg and type(cfg.hitRadiusFor) == "function" then
		local ok, v = pcall(cfg.hitRadiusFor, LocalPlayer)
		if ok and type(v) == "number" then return v end
	end
	return 3.6
end

-- Monta throwCF/aimPoint/claim equivalentes ao predictThrow do jogo, só que
-- mirando no alvo: origin fica na linha da câmera (como o jogo calcula,
-- inclusive o piso de 2 st do AIM_ORIGIN_FORWARD quando aimActive), aim no
-- alvo, part/pos saem de um Spherecast no alvo com o raio original (igual
-- targetSpherecast), land/landPart de um Raycast só no cenário (exclui
-- self, Bots, todos os personagens e visuais, igual o jogo), sg = hash do
-- model do part.
function G9.rewriteFor(target, camCF, aimActive)
	local char = LocalPlayer.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (hrp and camCF and target and target.Parent) then return nil end
	local camPos = camCF.Position
	local look = camCF.LookVector
	local part = G9.bestPart(target, camPos, look)
	if not part then return nil end
	local rootPos = hrp.Position
	local tpos = part.Position
	if (tpos - rootPos).Magnitude < 1 then return nil end
	local rel = (rootPos + Vector3.new(0, 1, 0)) - camPos
	local along = rel:Dot(look)
	if along < 0 then along = 0 end
	if aimActive and along < 2 then along = 2 end
	local origin = camPos + look * along
	local d = tpos - origin
	local dm = d.Magnitude
	if dm < 1 then return nil end
	local dir = d / dm
	local aim = origin + dir * dm
	local r = G9.baseRadiusFor(target)
	-- raycast de cenário: exclui self, Bots, todos os personagens e visuais
	local filt = { char }
	local dc = char:FindFirstChild("DaggerContainer")
	if dc then filt[#filt + 1] = dc end
	local bots = Workspace:FindFirstChild("Bots")
	if bots then filt[#filt + 1] = bots end
	for _, p in ipairs(Players:GetPlayers()) do
		if p.Character then filt[#filt + 1] = p.Character end
	end
	for _, ch in ipairs(Workspace:GetChildren()) do
		local n = ch.Name
		if n == "__DaggerVisual" or string.sub(n, 1, 12) == "ThrownDagger" then
			filt[#filt + 1] = ch
		end
	end
	local wparams = RaycastParams.new()
	wparams.FilterType = Enum.RaycastFilterType.Exclude
	wparams.FilterDescendantsInstances = filt
	wparams.IgnoreWater = true
	local res = Workspace:Raycast(origin, dir * 500, wparams)
	-- spherecast só no alvo (Include), igual o targetSpherecast do jogo
	local iparams = RaycastParams.new()
	iparams.FilterType = Enum.RaycastFilterType.Include
	iparams.FilterDescendantsInstances = { target }
	iparams.IgnoreWater = true
	local hitPart, hitPos = nil, nil
	local sc = nil
	if Workspace.Spherecast then
		sc = Workspace:Spherecast(origin, r, dir * 500, iparams)
	else
		local rr = Workspace:Raycast(origin, dir * 500, iparams)
		if rr then
			hitPos = rr.Position - dir * r
			sc = { Instance = rr.Instance, Position = hitPos }
		end
	end
	-- igual o predictThrow: parede/cenario antes do alvo bloqueia o hit
	-- (land mais perto que o pos, ou raycast ate o pos batendo antes)
	if sc then
		local sPart = sc.Instance
		local sPos = sc.Position
		local sd = (sPos - origin).Magnitude
		local blocked = false
		if res and (res.Position - origin).Magnitude < sd - 0.05 then
			blocked = true
		else
			local ray2 = Workspace:Raycast(origin, sPos - origin, wparams)
			if ray2 and (ray2.Position - origin).Magnitude < sd - 0.05 then blocked = true end
		end
		if not blocked then hitPart, hitPos = sPart, sPos end
	end
	local model = nil
	if hitPart then model = hitPart:FindFirstAncestorOfClass("Model") or target end
	local claim = {
		aim = aim,
		origin = origin,
		part = hitPart,
		pos = hitPos,
		land = res and res.Position or nil,
		landPart = res and res.Instance or nil,
		fx = true,
		sg = G9.sgHash(model),
	}
	return CFrame.new(rootPos, tpos), tpos, claim
end

-- Monta o plano de reescrita do proximo DaggerThrowEvent:FireServer.
-- Roda no tick (fora do hook): no Delta, chamar metodo em Instance dentro
-- do hook zera o estado do namecall e o oldName seguinte quebra.
function G9.makePlan(now)
	G9.plan = nil
	if not (Config.G9Attack.Enabled or Config.G9Hit.Enabled) then return nil end
	if not G9.ready then pcall(G9.ensure) end
	if not G9.ready then return nil end
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local camCF = cam.CFrame
	local target = nil
	if Config.G9Attack.Enabled then
		local at = G9.aimTarget
		local pl = at and Players:GetPlayerFromCharacter(at) or nil
		if at and at.Parent and G9.aimPart(at) and not G9.immune(at, pl, Workspace:GetServerTimeNow()) then
			target = at
		end
	end
	if not target and Config.G9Hit.Enabled then
		local okT, t = pcall(G9.bestTarget, "magnet")
		if okT and t then target = t end
	end
	if not target and Config.G9Attack.Enabled then
		local okT, t = pcall(G9.bestTarget, "auto")
		if okT and t then target = t end
	end
	if not target then return nil end
	local okR, ncf, naim, nclaim = pcall(G9.rewriteFor, target, camCF, false)
	if not okR or not ncf then return nil end
	G9.plan = {
		target = target, ncf = ncf, naim = naim, claim = nclaim,
		at = (type(now) == "number" and now) or os.clock(),
	}
	return G9.plan
end

-- ── hitbox expander: muta o Config do jogo (aim assist + hit radius) ──
function G9.restoreHitConfig()
	local cfg = G9.cfg
	if not cfg or not G9.cfgApplied then return end
	local o = G9.cfgOrig
	if o then
		cfg.hitRadiusFor = o.hitRadiusFor
		cfg.crowHitRadiusFor = o.crowHitRadiusFor
		cfg.ASSIST_ANGLE = o.ASSIST_ANGLE
		cfg.ASSIST_STRENGTH = o.ASSIST_STRENGTH
		cfg.ASSIST_MAX_MISS = o.ASSIST_MAX_MISS
		cfg.ASSIST_RANGE = o.ASSIST_RANGE
		cfg.ASSIST_LOS = o.ASSIST_LOS
		cfg.ASSIST_PC_MUL = o.ASSIST_PC_MUL
	end
	G9.cfgApplied = false
	G9.cfgRadius = nil
end

function G9.applyHitConfig()
	local cfg = G9.cfg
	if not cfg then
		pcall(G9.ensure)
		cfg = G9.cfg
		if not cfg then return false end
	end
	if not G9.cfgOrig then
		G9.cfgOrig = {
			hitRadiusFor = cfg.hitRadiusFor,
			crowHitRadiusFor = cfg.crowHitRadiusFor,
			ASSIST_ANGLE = cfg.ASSIST_ANGLE,
			ASSIST_STRENGTH = cfg.ASSIST_STRENGTH,
			ASSIST_MAX_MISS = cfg.ASSIST_MAX_MISS,
			ASSIST_RANGE = cfg.ASSIST_RANGE,
			ASSIST_LOS = cfg.ASSIST_LOS,
			ASSIST_PC_MUL = cfg.ASSIST_PC_MUL,
		}
	end
	-- raio original (antes de mutar) pro claim.pos do rewriteFor
	if type(G9.baseRadius) ~= "number" and type(G9.cfgOrig.hitRadiusFor) == "function" then
		local ok, v = pcall(G9.cfgOrig.hitRadiusFor, LocalPlayer)
		if ok and type(v) == "number" then G9.baseRadius = v end
	end
	if type(G9.baseCrowRadius) ~= "number" and type(G9.cfgOrig.crowHitRadiusFor) == "function" then
		local ok, v = pcall(G9.cfgOrig.crowHitRadiusFor, LocalPlayer)
		if ok and type(v) == "number" then G9.baseCrowRadius = v end
	end
	if not Config.G9Hit.Enabled then
		G9.restoreHitConfig()
		return true
	end
	local r = math.clamp(tonumber(Config.G9Hit.Radius) or 12, 1, 60)
	if G9.cfgApplied and G9.cfgRadius == r then return true end
	G9.cfgApplied = true
	G9.cfgRadius = r
	cfg.hitRadiusFor = function() return r end
	cfg.crowHitRadiusFor = function() return r end
	cfg.ASSIST_ANGLE = 89
	cfg.ASSIST_STRENGTH = 1
	cfg.ASSIST_MAX_MISS = r
	cfg.ASSIST_RANGE = 500
	cfg.ASSIST_LOS = false
	cfg.ASSIST_PC_MUL = 1
	return true
end

-- ── arma / disparo ───────────────────────────────────────────────────
function G9.validDaggerName(name)
	local valid = G9.cfg and G9.cfg.VALID_DAGGERS
	if type(valid) == "table" then return valid[name] == true end
	return string.sub(tostring(name), 1, 6) == "Dagger"
end

function G9.daggerTool()
	local char = LocalPlayer.Character
	if not char then return nil end
	local tool = char:FindFirstChildOfClass("Tool")
	if tool and tool:IsA("Tool") and G9.validDaggerName(tool.Name) then return tool end
	for _, ch in ipairs(char:GetChildren()) do
		if ch:IsA("Tool") and G9.validDaggerName(ch.Name) then return ch end
	end
	local bp = LocalPlayer:FindFirstChild("Backpack")
	if bp then
		for _, ch in ipairs(bp:GetChildren()) do
			if ch:IsA("Tool") and G9.validDaggerName(ch.Name) then return ch end
		end
	end
	return nil
end

function G9.ensureDagger()
	local char = LocalPlayer.Character
	if not char then return nil end
	local t = G9.daggerTool()
	if not t then return nil end
	if t.Parent == char then return t end
	local hum = char:FindFirstChildOfClass("Humanoid")
	if hum then pcall(function() hum:EquipTool(t) end) end
	return t
end

-- fallback sem _G: monta o payload cru e manda no remote (o hook reescreve
-- mira/claim se auto attack/ímã estiverem ligados).
function G9.rawThrow()
	local char = LocalPlayer.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	local tool = G9.daggerTool()
	local handle = tool and (tool:FindFirstChild("Handle") or tool:FindFirstChild("Handle1"))
	if not handle and char then
		local dc = char:FindFirstChild("DaggerContainer")
		handle = dc and (dc:FindFirstChild("Handle") or dc:FindFirstChild("Handle1"))
	end
	local cam = Workspace.CurrentCamera
	if not (G9.remoteThrow and hrp and handle and cam) then return false end
	local props = { Size = handle.Size, Color = handle.Color, Material = handle.Material }
	local mesh = handle:FindFirstChildWhichIsA("SpecialMesh")
	if mesh then
		props.MeshId = mesh.MeshId
		props.MeshScale = mesh.Scale
	end
	local gtok = type(_G) == "table" and tonumber(_G.DaggerThrowToken) or 0
	local tok = math.max(gtok or 0, tonumber(G9.rawTok) or 0, tonumber(G9.lastToken) or 0) + 1
	G9.rawTok = tok
	if type(_G) == "table" and type(_G.DaggerThrowToken) == "number" then _G.DaggerThrowToken = tok end
	local camCF = cam.CFrame
	local tgt = G9.aimTarget
	local part = tgt and G9.aimPart(tgt) or nil
	local rootPos = hrp.Position
	local tpos = part and part.Position or (rootPos + camCF.LookVector * 100)
	G9.rawUsed = true
	G9.remoteThrow:FireServer(props, CFrame.new(rootPos, tpos), tpos, tok, camCF, nil, nil, nil)
	return true
end

function G9.triggerThrow()
	if type(_G) == "table" and type(_G.DaggerTriggerThrowOnly) == "function" then
		G9.rawUsed = false
		local ok, err = pcall(_G.DaggerTriggerThrowOnly)
		if not ok then print("[Nyx] G9 trigger erro: " .. tostring(err)) end
		return ok
	end
	return G9.rawThrow()
end

function G9.triggerTeleport()
	if not G9.rawUsed and type(_G) == "table" and type(_G.DaggerTriggerTeleport) == "function" then
		pcall(_G.DaggerTriggerTeleport)
		return true
	end
	if G9.remoteTp then
		pcall(function() G9.remoteTp:FireServer(true) end)
		G9.tpPending = false
		G9.stuckTarget = nil
		return true
	end
	return false
end

function G9.refreshStatus()
	if not G9.ready and (Config.G9Attack.Enabled or Config.G9Hit.Enabled) then
		G9.attackStatus = "aguardando: " .. G9.missing()
		G9.hitStatus = "aguardando: " .. G9.missing()
		G9.pushUI()
		return
	end
	local raw = (type(_G) == "table" and type(_G.DaggerTriggerThrowOnly) == "function") and "jogo" or "raw"
	if Config.G9Attack.Enabled then
		if G9.aimTarget and G9.aimTarget.Parent then
			G9.attackStatus = string.format("alvo: %s · %.0f st · %.0f° · arremessos %d · hits %d · falhas %d · tp %d (%s)",
				G9.aimTarget.Name, G9.pickDist or 0, G9.pickAngle or 0, G9.throwN, G9.hitN, G9.failN, G9.tpN, raw)
		else
			G9.attackStatus = string.format("sem alvo no FOV · arremessos %d · hits %d · falhas %d · tp %d (%s)",
				G9.throwN, G9.hitN, G9.failN, G9.tpN, raw)
		end
	else
		G9.attackStatus = "auto attack desligado"
	end
	if Config.G9Hit.Enabled then
		local r = math.clamp(tonumber(Config.G9Hit.Radius) or 12, 1, 60)
		G9.hitStatus = string.format("ímã: %.0f st ao redor da mira · redirecionados %d · hits %d · falhas %d",
			r, G9.redirN, G9.hitN, G9.failN)
	else
		G9.hitStatus = "hitbox desligada"
	end
	G9.pushUI()
end

function G9.tick()
	local now = os.clock()
	if not G9.ready then pcall(G9.ensure) end
	if G9.cfg then pcall(G9.applyHitConfig) end
	if Config.G9Attack.Enabled then
		if G9.tpPending then
			if now - G9.lastHitAt > 2.5 then
				G9.tpPending = false
			elseif now - G9.lastHitAt >= 0.35 then
				pcall(G9.triggerTeleport)
			end
		end
		local char = LocalPlayer.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		local locked = (type(_G) == "table" and (_G.DaggerLobbyLock == true or _G.DaggerKnocked == true or _G.DaggerSpectateLock == true))
		if char and hum and hum.Health > 0 and not locked then
			pcall(G9.ensureDagger)
			local okT, tgt, dist, ang = pcall(G9.bestTarget, "auto")
			if okT then
				G9.aimTarget = tgt
				if dist then G9.pickDist = dist end
				if ang then G9.pickAngle = ang end
			else
				G9.aimTarget = nil
			end
			pcall(G9.makePlan, now)
			if G9.aimTarget and not G9.tpPending and G9.plan then
				local cd = math.clamp(tonumber(Config.G9Attack.Interval) or 0.8, 0.75, 2)
				if now - G9.lastCallAt >= cd then
					G9.lastCallAt = now
					pcall(G9.triggerThrow)
				end
			end
		else
			G9.aimTarget = nil
			G9.plan = nil
		end
	end
	if now - (G9.lastSayAt or 0) >= 0.2 then
		G9.lastSayAt = now
		pcall(G9.refreshStatus)
	end
end

function G9.sync()
	local want = Config.G9Attack.Enabled == true or Config.G9Hit.Enabled == true
	if want and not G9.running then
		G9.running = true
		G9.gen = G9.gen + 1
		local gen = G9.gen
		task.spawn(function()
			while G9.running and G9.gen == gen do
				local ok, err = pcall(G9.tick)
				if not ok then print("[Nyx] G9 erro: " .. tostring(err)) end
				task.wait(0.05)
			end
		end)
	elseif not want and G9.running then
		G9.running = false
		G9.gen = G9.gen + 1
		G9.aimTarget = nil
		G9.tpPending = false
		G9.plan = nil
	end
	pcall(G9.applyHitConfig)
	pcall(G9.refreshStatus)
end

function G9.boot()
	pcall(G9.ensure)
	if Config.G9Hit.Enabled then pcall(G9.applyHitConfig) end
	if Config.G9Attack.Enabled or Config.G9Hit.Enabled then pcall(G9.sync) end
end

function G9.shutdown()
	G9.gen = G9.gen + 1
	G9.running = false
	G9.aimTarget = nil
	G9.tpPending = false
	G9.plan = nil
	pcall(G9.restoreHitConfig)
	if G9.stickConn then pcall(function() G9.stickConn:Disconnect() end) end
	G9.stickConn = nil
	G9.ui = nil
end

--───────────────────────────── JOGO 10 · FUTEBOL 1v1 ────────────────
-- PlaceId 109422821989502 (duelo de pênaltis: um chuta, o outro é goleiro).
-- Nada de hook: o hub lê os módulos que o próprio jogo já usa (cache
-- compartilhado) e fala o mesmo protocolo do remote DuelInput.
--   Players.LocalPlayer.PlayerScripts.Client.{State,View}
--   ReplicatedStorage.Shared.{Config,BallPath,Arena,Shot,Reach,VolleyRange,Training}
--   ReplicatedStorage.Remotes.DuelInput ("kick"/"release"/"nudge"/"save"/"catch")
-- Features (Config.G10*):
--   · Auto save  — lê State.balls[].windup/plan (a trajetória já replicada
--     pro goleiro) e dispara o save na hora certa: Space via
--     VirtualInputManager (o Control do jogo faz o mergulho/pulo, manda
--     "save" e roda o checkCatch com o reach de mergulho real); sem VIM,
--     replica o startMove (mesma conta de p0/p1/stop/slide) + "save" direto
--     e move o HRP no onFrame.
--   · Mostrar alcance — toggle do ReachDebug do próprio jogo (cilindro do
--     reach real + caixas das luvas + fantasma do near). Só visual.
--     Reach.person NUNCA é mutado: mentir nele fazia o checkCatch prever
--     defesa fora do alcance, o View congelar a bola no state.caught e o
--     server recusar → bola travada e gol.
--   · ESP traj.  — Drawing: windup pelo VolleyRange.line, flight pelo
--     BallPath.positionAt(plan, t), círculo no alvo; cor pelo lado do gol.
--   · Auto shoot — na fase hold manda "kick" já mirando o canto longe do
--     goleiro e "release" (held = StrikeMax) perto do fim do windup, com
--     nudge de ±1,5 st (Shot.nudged) se o goleiro caiu pro mesmo lado.
--   · Auto curve — no chute manual escreve direto no registro do press do
--     Control (upvalue do release; achado por debug.getupvalue, getupvalue
--     global, getupvalues ou getgc(true) com press ativo) o vetor de
--     nudge que o Control mandaria se você arrastasse a mira: o "release"
--     do próprio jogo sai com x/y da curva e o server fecha o plano com
--     Shot.nudged (alvo final) e bend = base − final. Nudge depois do
--     release só mexe no preview, por isso o fallback por "nudge" (windup
--     do State) é só reserva. Curva pra fora (lado da mira, rumo à trave)
--     limitada pra ficar dentro do gol; sem espaço, curva pro centro.
--     Curva extra: slider "Força do chute" (25–100%); abaixo de 100 o hub
--     antecipa um "release" com held = pct × StrikeMax antes do auto-kick
--     (power(held) menor → curveScale maior: power 1 → reach 1.5 st,
--     power 0 → 3.0 st; vôo fica mais lento na mesma proporção).
--     Diagnóstico curto na aba (api/rec/nx/rel/bx/fx/plano/pow/apis).
--   · Só contra bot — partida real 1v1: no lobby manda "play" {mode="1v1"}
--     (o mesmo payload do pad) e, quando a sala entra em phase "loading"
--     (readyCheck, antes de começar), olha State.ring/keepers: se algum
--     adversário é kind=="human", manda "leave" {readyToken} e re-enfileira
--     (espera 3,5–6 s). Contra bot (stand-in) deixa rolar. Nunca em ranked,
--     tutorial, prática ou copa.
-- O estado fica em _G.__NyxG10 (o chunk principal está no limite de locals).
;(function()
	if not NYX_IS_G10 then return end

	local G10 = {
		ready = false, saidReady = false, tryAt = -10,
		cfg = nil, state = nil, view = nil, ballPath = nil, arena = nil, shot = nil,
		reach = nil, volley = nil, training = nil, duel = nil, control = nil,
		bound = false,
		-- status
		savesN = 0, shotsN = 0, saveNote = "", shootNote = "", lastShotDesc = "",
		lastTryAt = -10, diveDoneAt = -10, savedId = nil,
		-- alcance: ReachDebug do jogo (só visual)
		reachDebug = nil, reachShow = false,
		-- auto save
		busy = false, diving = false, dive = nil, vimChecked = false, vimOk = false, vim = nil,
		-- auto shoot
		shootKey = nil, shootStage = nil, shootOpp = nil, shootBase = nil,
		shootKickAt = -10, shootActAt = -10, shootSeen = false, lastSide = 0,
		oppId = nil, oppX = nil, oppT = 0, oppVx = 0, oppBaseY = nil,
		-- auto curve (chute manual): cur = nudge atual; rec/info = injeção local
		-- no registro do press do Control (release sai com a curva)
		curveKey = nil, curveCur = nil, curveRec = nil, curveInfo = nil, curveConn = nil,
		-- ctrlRecord multi-API + diagnóstico (api/rec/nx/rel/bx/fx/plano)
		curveApis = nil, curveGcAt = -10, curveGcRec = nil,
		curveSrc = nil, curvePlan = nil, curveLast = nil,
		-- só contra bot (partida real): botKey = match em que já mandou leave
		botKey = nil, botAt = -10, botWait = 0,
		-- trajetória
		traj = {}, dead = false,
	}

	local function serverNow()
		local ok, t = pcall(function() return workspace:GetServerTimeNow() end)
		return (ok and type(t) == "number") and t or 0
	end

	local function tryRequire(inst)
		if not inst then return nil end
		local ok, m = pcall(require, inst)
		if ok and type(m) == "table" then return m end
		return nil
	end

	local function myPerson()
		local attr = nil
		pcall(function() attr = LocalPlayer:GetAttribute("CatchReach") end)
		local p = nil
		pcall(function() p = G10.reach.person(attr) end)
		return p or { Side = 0, Up = 0 }
	end

	-- Reach.person NÃO é mutado. O Control/VolleyRange usam o mesmo
	-- Reach.person no checkCatch que gera o "catch" pro servidor, e o server
	-- valida com o reach real. Inflar o cliente fazia o checkCatch prever
	-- defesa fora do alcance, o reportCatch marcar state.caught (View congela
	-- a bola no ponto reportado) e o server recusar → bola travada e gol.
	-- "Mostrar alcance" só liga o ReachDebug do jogo (visual).
	function G10.syncReach()
		local want = (Config.G10Reach and Config.G10Reach.Show == true)
		local rd = G10.reachDebug
		if rd and type(rd.set) == "function" then
			if (rd.on == true) ~= want then pcall(rd.set, want) end
		end
		G10.reachShow = want
	end

	function G10.ensure()
		if G10.ready then
			if G10.duel and G10.duel.Parent and G10.state and G10.state.balls then return true end
			G10.ready = false
		end
		local nowC = os.clock()
		if nowC - G10.tryAt < 0.5 then return false end
		G10.tryAt = nowC
		local rs = ReplicatedStorage
		local shared = rs:FindFirstChild("Shared")
		local remotes = rs:FindFirstChild("Remotes")
		local ps = LocalPlayer:FindFirstChild("PlayerScripts")
		local client = ps and ps:FindFirstChild("Client")
		if shared then
			if not G10.cfg then G10.cfg = tryRequire(shared:FindFirstChild("Config")) end
			if not G10.ballPath then G10.ballPath = tryRequire(shared:FindFirstChild("BallPath")) end
			if not G10.arena then G10.arena = tryRequire(shared:FindFirstChild("Arena")) end
			if not G10.shot then G10.shot = tryRequire(shared:FindFirstChild("Shot")) end
			if not G10.reach then G10.reach = tryRequire(shared:FindFirstChild("Reach")) end
			if not G10.volley then G10.volley = tryRequire(shared:FindFirstChild("VolleyRange")) end
			if not G10.training then G10.training = tryRequire(shared:FindFirstChild("Training")) end
		end
		if remotes and not G10.duel then
			local r = remotes:FindFirstChild("DuelInput")
			if r and r:IsA("RemoteEvent") then G10.duel = r end
		end
		if client then
			if not G10.state then G10.state = tryRequire(client:FindFirstChild("State")) end
			if not G10.view then G10.view = tryRequire(client:FindFirstChild("View")) end
			if not G10.control then G10.control = tryRequire(client:FindFirstChild("Control")) end
			if not G10.reachDebug then G10.reachDebug = tryRequire(client:FindFirstChild("ReachDebug")) end
		end
		G10.ready = (G10.cfg ~= nil and G10.ballPath ~= nil and G10.arena ~= nil and G10.shot ~= nil
			and G10.reach ~= nil and G10.volley ~= nil and G10.state ~= nil and G10.duel ~= nil)
		if G10.ready then
			if not G10.saidReady then
				G10.saidReady = true
				print("[Nyx] G10 módulos ok")
			end
			pcall(G10.syncReach)
			if not G10.bound then pcall(G10.bind) end
		end
		return G10.ready
	end

	function G10.bind()
		local st = G10.state
		if G10.bound or not st or type(st.on) ~= "function" then return end
		G10.bound = true
		pcall(st.on, "kick", function(ev) pcall(G10.onKickEvent, ev) end)
		pcall(st.on, "goal", function() pcall(G10.onRoundEnd) end)
		pcall(st.on, "miss", function() pcall(G10.onRoundEnd) end)
		pcall(st.on, "snapshot", function() pcall(G10.onSnapshot) end)
		pcall(st.on, "fakeEnd", function() G10.windupPred, G10.pendingAt = nil, nil end)
		if not G10.curveConn then
			local okC, conn = pcall(function()
				return RunService.RenderStepped:Connect(function() pcall(G10.curveLocalStep) end)
			end)
			if okC then G10.curveConn = conn end
		end
	end

	-- aprende a latência do evento "kick" (agora - t0 do plano) e o desvio
	-- entre o fim previsto do windup e o t0 real, pra prever chute rápido.
	function G10.onKickEvent(ev)
		G10.savedId = nil
		G10.savedPlan = nil
		local nowSrv = serverNow()
		local plan = type(ev) == "table" and ev.plan or nil
		-- diagnóstico do auto curve: alvo final que o server usou no plano
		G10.curvePlan = nil
		local st = G10.state
		if st and type(plan) == "table" and plan.to ~= nil and G10.arena
			and type(st.seatOf) == "function" and ev.shooter ~= nil and ev.shooter == st.myId then
			local seat = nil
			pcall(function() seat = st.seatOf(ev.target) end)
			if not seat then
				local opp = 0
				pcall(function() opp = st.opponent() end)
				if opp and opp ~= 0 then pcall(function() seat = st.seatOf(opp) end) end
			end
			if seat then
				local okL, px, py = pcall(G10.arena.toLocal, seat, plan.to)
				if okL and type(px) == "number" then
					G10.curvePlan = { x = px, y = type(py) == "number" and py or 0, power = tonumber(ev.power) or 1 }
				end
			end
		end
		if nowSrv > 0 and type(plan) == "table" and type(plan.t0) == "number" then
			local lag = math.clamp(nowSrv - plan.t0, 0, 0.35)
			G10.kickLag = G10.kickLag and (G10.kickLag * 0.7 + lag * 0.3) or lag
			if G10.windupPred and G10.windupPred.ball == ev.ball then
				local bias = math.clamp(plan.t0 - G10.windupPred.tLeave, -0.4, 0.4)
				G10.windupBias = G10.windupBias and (G10.windupBias * 0.7 + bias * 0.3) or bias
				G10.windupPred = nil
			end
		end
		if Config.G10Save and Config.G10Save.Enabled then
			if nowSrv > 0 then pcall(G10.maybeSave, nowSrv) end
		end
	end

	function G10.onRoundEnd()
		G10.shootStage = nil
		G10.shootKey = nil
		G10.windupPred = nil
		local src = G10.curveInfo or G10.curveCur
		if src and type(src.bx) == "number" and type(src.fx) == "number" then
			G10.curveLast = { bx = src.bx, fx = src.fx, yielded = src.yielded == true, lowSent = src.sentLow == true }
		end
		G10.curveKey, G10.curveCur = nil, nil
		G10.curveRec, G10.curveInfo = nil, nil
	end

	function G10.onSnapshot()
		G10.savedId = nil
		G10.savedPlan = nil
		G10.windupPred = nil
		G10.pendingAt = nil
		G10.oppId, G10.oppX, G10.oppT, G10.oppVx, G10.oppBaseY = nil, nil, 0, 0, nil
	end

	function G10.vimReady()
		if G10.vimChecked then return G10.vimOk end
		G10.vimChecked = true
		G10.vimOk = false
		pcall(function()
			local v = game:GetService("VirtualInputManager")
			if v and v.SendKeyEvent then G10.vim = v; G10.vimOk = true end
		end)
		return G10.vimOk
	end

	function G10.slideTime()
		local K = G10.cfg and G10.cfg.Keeper or {}
		local base = K.DiveTime or 0.38
		local st = G10.state
		if G10.training and G10.training.dive and st and st.trainOf then
			local ok, tr = pcall(st.trainOf, st.myId)
			if ok and tr then
				local ok2, d = pcall(G10.training.dive, tr)
				if ok2 and type(d) == "number" then return d end
			end
		end
		return base
	end

	-- ── auto save: simulação do checkCatch do jogo ─────────────────────
	-- O jogo só marca defesa quando a bola passa dentro do cilindro do
	-- goleiro: distância horizontal (XZ) até o keeper <= raio E altura da
	-- bola <= reach (VolleyRange.touch/reachAt + Reach). Raio/altura mudam
	-- com o movimento: de pé, pulo, mergulho (janela slide+0.05, high ou
	-- não) e a queda depois do mergulho. Em vez de um lead fixo pelo
	-- cruzamento (que fazia pular antes da bola chegar e morria em chute
	-- forte), simulamos BallPath.positionAt contra esse movimento e
	-- escolhemos o instante exato de disparar o save() do Control.

	local function kslidef(q)
		q = math.clamp(q, 0, 1)
		return 1 - (1 - q) * (1 - q)
	end

	-- raio/altura que o reachAt do jogo devolve pro movimento no tempo e
	local function kreach(K, p, kind, e, slide, high)
		local side = (p and p.Side) or 0
		local up = (p and p.Up) or 0
		local cr = K.CatchRadius or 2.2
		local dt = K.DiveTime or 0.38
		if kind == "jump" then
			if e >= 0 and e <= (K.JumpTime or 0.5) then
				return cr + side, K.JumpReach or 8
			end
		elseif kind == "dive" then
			local sl = slide or dt
			local clock = e
			if sl ~= dt and sl > 0 then
				if e < sl then clock = e * dt / sl else clock = e - sl + dt end
			end
			if e >= 0 and clock < dt + 0.05 then
				if high then
					return (K.DiveCatchRadius or 3) + side, K.HighDiveReach or 8
				end
				return (K.DiveCatchRadius or 3) + side, (K.DiveReach or 5.2) + up
			end
			local dtime = K.DownTime or 0.5
			if e >= 0 and e <= sl + dtime then
				local dl = K.DownLie or 0.2
				local v = math.clamp((clock - dt - dl) / math.max(dtime - dl, 1e-6), 0, 1)
				local downR = (K.DownReach or 3) + up
				return (K.DownCatchRadius or 3.5) + side, downR + ((K.StandReach or 5.6) - (K.DownReach or 3)) * v
			end
		end
		return cr + side, (K.StandReach or 5.6) + up
	end

	-- melhor folga de defesa do movimento (kind/dir começando em tD) ao
	-- longo das amostras da bola; nil = não alcança com margem rm/hm.
	function G10.evalCatch(samples, ctx, kind, dir, tD, rm, hm)
		local K, p = ctx.K, ctx.p
		local slide, kx0, kz = ctx.slide, ctx.kx, ctx.kz
		local dt = K.DiveTime or 0.38
		local stop, high, maxE = 0, false, math.huge
		if kind == "dive" then
			high = ctx.high
			if (ctx.windup and tD < ctx.t0 + (G10.kickLag or 0.06)) or tD >= ctx.tCross then
				-- flightAlong ignora windup/bola que já passou do cruzamento
				stop = K.DiveDistance or 10
			else
				local v = dir * (ctx.bxCross - kx0)
				local hands = high and (K.HighDiveHands or 1.1) or (K.DiveHands or 2.4)
				if v <= 0 then
					stop = K.DiveDistance or 10
				else
					stop = math.clamp(v - hands, K.DiveMin or 1, K.DiveDistance or 10)
				end
			end
		elseif kind == "jump" then
			maxE = K.JumpTime or 0.5
		end
		local s0 = samples[1]
		if not s0 then return nil end
		local i0 = 1
		if tD > s0.t then
			i0 = math.max(1, math.ceil((tD - s0.t) / 0.01 - 1e-9) + 1)
		end
		local best = nil
		for i = i0, #samples do
			local s = samples[i]
			local e = s.t - tD
			if e <= maxE then
				local kx = kx0
				if kind == "dive" then
					local xL = (dir < 0) and (ctx.xNeg or ctx.xLen) or ctx.xLen
					kx = kx0 + dir * math.min(kslidef(e / math.max(slide, 1e-3)) * (xL or 10), stop)
				end
				local R, top = kreach(K, p, kind, e, slide, high)
				local dx, dz = s.x - kx, s.z - kz
				local d2 = dx * dx + dz * dz
				local rEff = R - rm
				if rEff > 0.25 and d2 <= rEff * rEff and s.y <= top - hm then
					local slack = rEff - math.sqrt(d2)
					if not best or slack > best.slack then
						best = { t = s.t, slack = slack, x = s.x }
					end
				end
			end
		end
		return best
	end

	function G10.samplePath(plan, tFrom, tTo, seat)
		local bp, arena = G10.ballPath, G10.arena
		local out = {}
		if tTo < tFrom then return out end
		local n = math.max(1, math.ceil((tTo - tFrom) / 0.01))
		for i = 0, n do
			local t = math.min(tTo, tFrom + i * 0.01)
			local ok, pos = pcall(bp.positionAt, plan, t)
			if ok and pos then
				local ok2, x, y, z = pcall(arena.toLocal, seat, pos)
				if ok2 and type(x) == "number" then
					out[#out + 1] = { t = t, x = x, y = y or 0, z = z or 0 }
				end
			end
		end
		return out
	end

	-- Heat.flight: base * (min/base)^(heat/(kicks-1)) + ExtraFlight
	function G10.heatFlight(heat)
		local H = G10.cfg and G10.cfg.Heat
		if not (H and type(H.Flight) == "table" and #H.Flight > 0) then return 0.586 end
		local base = H.Flight[1]
		local last = H.Flight[#H.Flight]
		local kicks = math.max(((H.Rally and H.Rally.Kicks) or 9) - 1, 1)
		local h = math.clamp(tonumber(heat) or 0, 0, kicks)
		return base * (last / base) ^ (h / kicks) + (H.ExtraFlight or 0)
	end

	-- plano sintético pro windup (from/to + t0 previsto do leave + flight do heat)
	function G10.windupPlan(ball, nowSrv)
		local w = ball and ball.windup
		local bp, cfg = G10.ballPath, G10.cfg
		if not (w and w.from and w.to and bp and cfg) then return nil, nil end
		local Sh = cfg.Shot or {}
		local tLeave = (tonumber(w.t0) or nowSrv) + (tonumber(w.credit) or 0)
			+ (Sh.MaxHold or 0.5) + (G10.windupBias or 0)
		local flight = G10.heatFlight(ball.heat or 0)
		local arc = (cfg.Ball and cfg.Ball.KickArc) or 0.4
		local plan = nil
		if type(bp.new) == "function" then
			local ok, p = pcall(bp.new, nil, w.from, w.to, tLeave, flight, arc, "net", nil, nil, nil)
			if ok and type(p) == "table" then plan = p end
		end
		if not plan then
			plan = { from = w.from, to = w.to, t0 = tLeave, flight = flight, arc = arc, after = "net" }
		end
		return plan, tLeave
	end

	function G10.makeCtx(plan, id, nowSrv, windup)
		local st, arena, bp = G10.state, G10.arena, G10.ballPath
		if not (st and arena and bp and plan and plan.from and plan.to) then return nil end
		local seat = nil
		pcall(function() seat = st.seatOf(st.myId) end)
		if not seat then return nil end
		local K = G10.cfg.Keeper or {}
		local ch = LocalPlayer.Character
		local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
		local kx, kz, xLen, xNeg = 0, 2.5, K.DiveDistance or 10, K.DiveDistance or 10
		if hrp then
			local okL, lx, _, lz = pcall(arena.toLocal, seat, hrp.Position)
			if okL and type(lx) == "number" then
				kx = lx
				if type(lz) == "number" then kz = lz end
			end
			for _, d in ipairs({ 1, -1 }) do
				local okC, p1 = pcall(arena.clampWorld, seat, hrp.Position + seat.right * (d * (K.DiveDistance or 10)))
				if okC and p1 then
					local okL2, lx2 = pcall(arena.toLocal, seat, p1)
					if okL2 and type(lx2) == "number" then
						local L = (lx2 - kx) * d
						if L > 1 then
							if d > 0 then xLen = L else xNeg = L end
						end
					end
				end
			end
		end
		local t0 = tonumber(plan.t0) or nowSrv
		local flight = tonumber(plan.flight) or 0
		if flight <= 0 then return nil end
		local tArr = t0 + flight
		local tCatch = nil
		if type(bp.catchUntil) == "function" then
			local okCU, tc = pcall(bp.catchUntil, plan, seat.look)
			if okCU and type(tc) == "number" then tCatch = tc end
		end
		if not tCatch then tCatch = tArr + 0.15 end
		tCatch = math.min(tCatch, tArr + 0.25)
		if tCatch < nowSrv - 0.02 then return nil end
		local tCross = bp.timeAtChord(plan, arena.judgeU(seat, plan.from, plan.to))
		if type(tCross) ~= "number" then tCross = tArr end
		local bxCross, byCross = 0, 0
		local okP, pCross = pcall(bp.positionAt, plan, tCross)
		if okP and pCross then
			local okL3, cx, cy = pcall(arena.toLocal, seat, pCross)
			if okL3 and type(cx) == "number" then bxCross, byCross = cx, cy or 0 end
		end
		local tFrom = math.max(t0, nowSrv - 0.02)
		local samples = G10.samplePath(plan, tFrom, tCatch, seat)
		if #samples == 0 then return nil end
		local p = myPerson()
		local high = byCross > ((K.DiveReach or 5.2) + (p.Up or 0))
		return {
			plan = plan, id = id, seat = seat, windup = windup, t0 = t0, tArr = tArr, tCatch = tCatch,
			tCross = tCross, bxCross = bxCross, byCross = byCross, high = high, samples = samples,
			kx = kx, kz = kz, xLen = xLen, xNeg = xNeg, K = K, p = p,
			slide = G10.slideTime(), now0 = nowSrv + 0.01, nowSrv = nowSrv,
		}
	end

	function G10.threats(nowSrv, windupOk)
		local st = G10.state
		local out = {}
		if not (st and st.balls) then return out end
		if st.role ~= "keeper" or st.phase ~= "play" or st.myId == 0 or st.myKey == nil then return out end
		if st.myBall then
			local ok, b = pcall(st.myBall)
			if ok and b ~= nil then return out end
		end
		for _, ball in pairs(st.balls) do
			if ball.match == st.myKey then
				local mineSide = false
				pcall(function() mineSide = st.onMySide(ball.target) == true end)
				if mineSide then
					local plan = ball.plan
					if ball.phase == "flight" and ball.planKind == "kick" and plan and plan.from and plan.to then
						local cid = plan.id
						local caught = (cid ~= nil and st.caught and st.caught[cid] ~= nil)
						-- mesmo plano já defendido não repete; replan (tabela nova) pode
						local same = (cid ~= nil and cid == G10.savedId and G10.savedPlan == plan)
						if not caught and not same then
							local tArr = (tonumber(plan.t0) or 0) + (tonumber(plan.flight) or 0)
							if tArr + 0.25 > nowSrv then
								local ctx = G10.makeCtx(plan, cid, nowSrv, false)
								if ctx then
									ctx.ballId = ball.id
									out[#out + 1] = ctx
								end
							end
						end
					elseif windupOk and ball.phase == "windup" and ball.holder ~= st.myId
						and ball.windup and ball.windup.from and ball.windup.to then
						local sPlan, tLeave = G10.windupPlan(ball, nowSrv)
						if sPlan then
							local ctx = G10.makeCtx(sPlan, nil, nowSrv, true)
							if ctx then
								ctx.tLeave = tLeave
								ctx.ballId = ball.id
								out[#out + 1] = ctx
							end
						end
					end
				end
			end
		end
		table.sort(out, function(a, b) return a.tCatch < b.tCatch end)
		return out
	end

	-- varre o início do mergulho de tNow pra trás e devolve o mais tarde
	-- que ainda defende (com folga pra disparar antes de tNow).
	function G10.scanDive(ctx, nowSrv, exec, dir, rm, hm)
		local tNow = nowSrv + exec
		local tTop = ctx.tCatch - 0.01
		if tTop < tNow then
			local hit = G10.evalCatch(ctx.samples, ctx, "dive", dir, tNow, rm, hm)
			if hit then return { dir = dir, target = tNow, startNow = true, slack = hit.slack, x = hit.x } end
			return nil
		end
		local b, bHit = nil, nil
		local t = tTop
		while t >= tNow - 1e-6 do
			local hit = G10.evalCatch(ctx.samples, ctx, "dive", dir, t, rm, hm)
			if hit then
				b, bHit = t, hit
				break
			end
			t = t - 0.02
		end
		if not b then
			local hit = G10.evalCatch(ctx.samples, ctx, "dive", dir, tNow, rm, hm)
			if hit then return { dir = dir, target = tNow, startNow = true, slack = hit.slack, x = hit.x } end
			return nil
		end
		local target, hit = b, bHit
		for _, back in ipairs({ 0.03, 0.02, 0.01 }) do
			local tt = b - back
			if tt >= tNow then
				local h2 = G10.evalCatch(ctx.samples, ctx, "dive", dir, tt, rm, hm)
				if h2 then
					target, hit = tt, h2
					break
				end
			end
		end
		return { dir = dir, target = target, startNow = target <= tNow + 0.015, slack = hit.slack, x = hit.x }
	end

	function G10.planSave(ctx, nowSrv, exec)
		local K, p = ctx.K, ctx.p
		local rm, hm = 0.28, 0.22
		-- 1) de pé já cobre: o checkCatch do jogo pega sozinho, não mexe
		if G10.evalCatch(ctx.samples, ctx, "stand", 0, ctx.nowSrv, 0.02, 0.05) then return nil end
		local tNow = nowSrv + exec
		-- 2) pulo: cilindro fixo (CatchRadius+Side, JumpReach) por JumpTime
		local rj = (K.CatchRadius or 2.2) + ((p and p.Side) or 0) - rm
		local topJ = (K.JumpReach or 8) - hm
		local tHit0 = nil
		for _, s in ipairs(ctx.samples) do
			if s.t >= ctx.now0 then
				local dx, dz = s.x - ctx.kx, s.z - ctx.kz
				if dx * dx + dz * dz <= rj * rj and s.y <= topJ then
					tHit0 = s.t
					break
				end
			end
		end
		if tHit0 then
			local target = math.max(tHit0 - 0.05, tNow)
			local winHi = target + (K.JumpTime or 0.5)
			local okJ = false
			for _, s in ipairs(ctx.samples) do
				if s.t >= target then
					if s.t > winHi then break end
					local dx, dz = s.x - ctx.kx, s.z - ctx.kz
					if dx * dx + dz * dz <= rj * rj and s.y <= topJ then okJ = true break end
				end
			end
			if okJ then
				local fireAt = target - exec
				return {
					kind = "jump", dirX = 0, fireAt = fireAt, startAt = target,
					fireNow = fireAt <= nowSrv + 0.015,
					act = { kind = "jump", dirX = 0, tCross = ctx.tCross, x = ctx.bxCross, y = ctx.byCross, slide = ctx.slide, id = ctx.id, tStart = target },
				}
			end
		end
		-- 3) mergulho: varre os dois lados e fica com o início mais tarde
		local best = nil
		for _, dir in ipairs({ 1, -1 }) do
			local res = G10.scanDive(ctx, nowSrv, exec, dir, rm, hm)
			if res then
				if not best or res.target > best.target + 1e-6
					or (math.abs(res.target - best.target) <= 1e-6 and res.slack > best.slack) then
					best = res
				end
			end
		end
		if not best then return nil end
		local fireAt = best.target - exec
		return {
			kind = "dive", dirX = best.dir, fireAt = fireAt, startAt = best.target,
			fireNow = best.startNow or fireAt <= nowSrv + 0.015,
			act = { kind = "dive", dirX = best.dir, tCross = ctx.tCross, x = ctx.bxCross, y = ctx.byCross, slide = ctx.slide, id = ctx.id, tStart = best.target },
		}
	end

	function G10.maybeSave(nowSrv)
		if not G10.ready then return end
		local c = Config.G10Save
		if not (c and c.Enabled == true) then return end
		if G10.busy or G10.diving or G10.dive then return end
		local nowC = os.clock()
		if nowC - G10.diveDoneAt < 0.25 then return end
		local list = G10.threats(nowSrv, c.Windup == true)
		if #list == 0 then G10.pendingAt = nil return end
		local exec, rm, hm = 0.05, 0.28, 0.22
		local best = nil
		for _, ctx in ipairs(list) do
			local pl = G10.planSave(ctx, nowSrv, exec)
			if pl then
				if ctx.windup then
					-- no windup só antecipa se esperar o kick chegaria tarde
					if G10.windupPred and G10.windupPred.ball == ctx.ballId then
						pl = nil -- já antecipou esse windup; não repete
					end
				end
				if pl and ctx.windup then
					local reactAt = ctx.t0 + (G10.kickLag or 0.06) + exec
					local reactOk = false
					if pl.kind == "jump" then
						reactOk = pl.startAt >= reactAt
					else
						reactOk = G10.evalCatch(ctx.samples, ctx, "dive", pl.dirX, reactAt, rm, hm) ~= nil
					end
					if reactOk then pl = nil end
				end
				if pl and (not best or pl.fireAt < best.pl.fireAt) then
					best = { ctx = ctx, pl = pl }
				end
			end
		end
		if not best then G10.pendingAt = nil return end
		local ctx, pl = best.ctx, best.pl
		G10.pendingAt = pl.fireAt
		if not pl.fireNow then return end
		if nowC - G10.lastTryAt < 0.1 then return end
		if ctx.windup then
			G10.windupPred = { ball = ctx.ballId, tLeave = ctx.tLeave }
		elseif ctx.id ~= nil then
			G10.savedId = ctx.id
			G10.savedPlan = ctx.plan
		end
		G10.lastTryAt = nowC
		pcall(G10.performSave, pl.act, nowSrv)
	end

	-- ── auto curve (chute manual) ──────────────────────────────────────
	-- O chute manual sai do Control.press ("kick") com a mira do jogador
	-- (baseX/baseY no gol). O server fecha o plano do chute no "release",
	-- com o x/y do payload (Shot.nudged(base, nudge, power) → alvo final
	-- e bend = base − final); "nudge" depois do release só mexe na linha
	-- do preview (evento "line"), não na bola. Então a curva tem que ir no
	-- release do próprio Control: o registro do press ativo guarda n (o
	-- vetor do nudge) e o release manda x = n.X * side, y = n.Y. Todo frame
	-- o hub acha esse registro (upvalue de Control.release) enquanto o
	-- press manual está aberto e escreve mouse/n com o vetor da curva:
	-- pra fora, rumo à trave do lado da mira (limitado pro alvo final
	-- ficar dentro do gol); sem espaço, pro centro. Se você arrastar a
	-- mira (stick/touch/drag), o hub devolve o controle e deixa com você.
	-- O caminho por "nudge" do server (windup do State) fica só de
	-- reserva pra quando o registro local não aparece.
	local function isPressRecord(v)
		return type(v) == "table" and type(v.baseX) == "number" and type(v.side) == "number"
			and type(v.ball) == "table" and v.holdStart ~= nil and v.n ~= nil
	end

	local function findPressInList(list)
		for _, item in pairs(list) do
			if isPressRecord(item) then return item end
			if type(item) == "table" then
				if isPressRecord(item.value) then return item.value end
				if isPressRecord(item.val) then return item.val end
				if isPressRecord(item[2]) then return item[2] end
			end
		end
		return nil
	end

	-- resolve (uma vez) as APIs do executor. O Delta põe as globais dele no
	-- env léxico do script (getgc, getupvalue...), não no _G do jogo — por
	-- isso lookup direto + _G + getgenv() + getrenv().
	function G10.curveResolve()
		if G10.curveApis then return G10.curveApis end
		local function try(fn)
			local ok, v = pcall(fn)
			if ok then return v end
			return nil
		end
		local glob = try(function() return _G end)
		local genv = try(function() return getgenv() end)
		local renv = try(function() return getrenv() end)
		local function pick(name)
			local v = try(function()
				if name == "debug" then return debug end
				if name == "getupvalue" then return getupvalue end
				if name == "getupvalues" then return getupvalues end
				if name == "getgc" then return getgc end
				return nil
			end)
			if v == nil and type(glob) == "table" then v = rawget(glob, name) end
			if v == nil and type(genv) == "table" then v = rawget(genv, name) end
			if v == nil and type(renv) == "table" then v = rawget(renv, name) end
			return v
		end
		local apis = {}
		local dbg = pick("debug")
		if type(dbg) == "table" then
			if type(dbg.getupvalue) == "function" then apis.dbgGet = dbg.getupvalue end
			if type(dbg.getupvalues) == "function" then apis.dbgGetAll = dbg.getupvalues end
		end
		local gu = pick("getupvalue")
		if type(gu) == "function" then apis.guGet = gu end
		local gv = pick("getupvalues")
		if type(gv) == "function" then apis.gvGetAll = gv end
		local gc = pick("getgc")
		if type(gc) == "function" then apis.gc = gc end
		apis.hasGenv = (type(genv) == "table")
		G10.curveApis = apis
		return apis
	end

	-- registro do press ativo (v_u_56 do Control): tenta todas as APIs que
	-- o executor expõe, na ordem; getgc(true) só por último e com press
	-- manual ativo. G10.curveSrc = "dbg"/"gu"/"gv"/"gc".
	function G10.ctrlRecord()
		local ctl = G10.control
		if not (ctl and type(ctl.release) == "function") then return nil end
		local fn = ctl.release
		local apis = G10.curveResolve()

		-- 1) debug.getupvalue(f, i) → nome, valor (ou valor, nome)
		if apis.dbgGet then
			for i = 1, 24 do
				local ok, a, b = pcall(apis.dbgGet, fn, i)
				if not ok or (a == nil and b == nil) then break end
				if isPressRecord(a) then G10.curveSrc = "dbg"; return a end
				if isPressRecord(b) then G10.curveSrc = "dbg"; return b end
			end
		end
		if apis.dbgGetAll then
			local ok, list = pcall(apis.dbgGetAll, fn)
			if ok and type(list) == "table" then
				local found = findPressInList(list)
				if found then G10.curveSrc = "dbg"; return found end
			end
		end

		-- 2) getupvalue global (estilo Synapse): valor, nome (ou nome, valor)
		if apis.guGet then
			for i = 1, 24 do
				local ok, a, b = pcall(apis.guGet, fn, i)
				if not ok or (a == nil and b == nil) then break end
				if isPressRecord(a) then G10.curveSrc = "gu"; return a end
				if isPressRecord(b) then G10.curveSrc = "gu"; return b end
			end
		end

		-- 3) getupvalues(f) → tabela (valores ou {name=,value=})
		if apis.gvGetAll then
			local ok, list = pcall(apis.gvGetAll, fn)
			if ok and type(list) == "table" then
				local found = findPressInList(list)
				if found then G10.curveSrc = "gv"; return found end
			end
		end

		-- 4) getgc(true): varre a heap só com press manual ativo (máx 1x/0,5 s)
		if apis.gc then
			local st = G10.state
			local ball = nil
			if st and type(st.myBall) == "function" then pcall(function() ball = st.myBall() end) end
			local cached = G10.curveGcRec
			if ball and isPressRecord(cached) and cached.ball == ball and cached.button == "kick"
				and cached.fake ~= true and cached.done == nil and cached.cancelled == nil then
				G10.curveSrc = "gc"
				return cached
			end
			G10.curveGcRec = nil
			local nowC = os.clock()
			if nowC - (G10.curveGcAt or -10) < 0.5 then return nil end
			local ss = nil
			if type(ctl.shotState) == "function" then pcall(function() ss = ctl.shotState() end) end
			if not (ss and ss.fake == false and ss.cancelled == nil and ss.done == nil) then return nil end
			G10.curveGcAt = nowC
			if not ball then return nil end
			local ok, list = pcall(apis.gc, true)
			if ok and type(list) == "table" then
				for i = 1, #list do
					local v = list[i]
					if isPressRecord(v) and v.ball == ball and v.button == "kick"
						and v.fake == false and v.done == nil and v.cancelled == nil then
						G10.curveGcRec = v
						G10.curveSrc = "gc"
						return v
					end
				end
			end
		end
		return nil
	end

	function G10.curveLocalRestore()
		local rec = G10.curveRec
		local info = G10.curveInfo
		if info and info.ownHeld and rec then pcall(function() rec.held = nil end) end
		if rec and rec.mouse ~= nil then pcall(function() rec.mouse = Vector2.zero end) end
		G10.curveRec, G10.curveInfo = nil, nil
	end

	function G10.curveLocalStep()
		local c = Config.G10Curve
		if not (c and c.Enabled == true) then
			if G10.curveRec or G10.curveInfo then pcall(G10.curveLocalRestore) end
			return
		end
		if not G10.ready then return end
		local rec = G10.ctrlRecord()
		if not rec then
			G10.curveRec, G10.curveInfo = nil, nil
			return
		end
		if G10.curveRec ~= rec then
			G10.curveRec, G10.curveInfo = rec, nil
		end
		local info = G10.curveInfo
		if not info then
			local st = G10.state
			local ball = nil
			pcall(function() ball = st.myBall() end)
			if not (ball and rec.button == "kick" and not rec.fake and rec.ball == ball) then return end
			local cfg = G10.cfg or {}
			local half = tonumber(rec.half) or (cfg.Arena and cfg.Arena.GoalHalfWidth) or 13
			local cur = { half = half, bx = tonumber(rec.baseX) or 0, by = tonumber(rec.baseY) or 0 }
			local heldLow = G10.curveHeldLow()
			local nx, ny, fx, fy = G10.curveCalc(cur, { held = heldLow })
			if not nx then return end
			local side = tonumber(rec.side) or 1
			info = {
				key = tostring(ball.id) .. ":" .. tostring(ball.holdStart),
				tx = nx * side, nx = nx, ny = ny, fx = fx, fy = fy,
				bx = cur.bx, by = cur.by, half = half, heldLow = heldLow,
				active = true, yielded = false, ownHeld = false,
			}
			G10.curveInfo = info
			G10.curveLast = nil
			if info.heldLow and rec.held == nil then
				-- força baixa: bloqueia o release do Control (held cheio) já no press,
				-- antes de qualquer soltada do dedo; o hub manda o release com held menor
				pcall(function() rec.held = info.heldLow end)
				if rec.held == info.heldLow then info.ownHeld = true end
			end
		end
		if rec.done ~= nil or rec.cancelled ~= nil then return end
		if rec.held ~= nil and not info.ownHeld then return end -- bloqueio do próprio hub (força baixa) continua injetando
		if info.yielded then return end
		local stick, touch, drag = rec.stick, rec.touch, rec.drag
		if not (stick and touch and drag) then return end
		if drag.Magnitude > 0.5 then
			info.yielded = true -- você arrastou o dedo do chute (curva manual): devolve e deixa com você
			if info.ownHeld then
				info.ownHeld = false
				pcall(function() rec.held = nil end) -- destrava o release do Control
			end
			pcall(function() rec.mouse = Vector2.zero end)
			return
		end
		local other = stick + touch + drag
		local target = Vector2.new(info.tx, 0)
		rec.mouse = target - other -- trackPress soma stick+touch+drag+mouse em n
		rec.n = target -- e o release lê n na hora (mesmo antes do próximo trackPress)
	end

	-- linha curta de diagnóstico do auto curve (aba Futebol, embaixo do toggle)
	function G10.curveDiagText()
		local rec = G10.curveRec
		local info = G10.curveInfo or G10.curveCur or G10.curveLast
		local api = G10.curveSrc or "nenhuma"
		local recTxt = (rec and rec.n ~= nil and rec.done == nil and rec.cancelled == nil) and "1" or "0"
		local nxTxt, relTxt = "-", "-"
		if rec and rec.n then
			local nx = tonumber(rec.n.X)
			local side = tonumber(rec.side) or 1
			if nx then
				nxTxt = string.format("%+.2f", nx)
				relTxt = string.format("%+.2f", nx * side)
			end
		end
		local bxTxt, fxTxt = "-", "-"
		if info then
			if type(info.bx) == "number" then bxTxt = string.format("%+.1f", info.bx) end
			if type(info.fx) == "number" then fxTxt = string.format("%+.1f", info.fx) end
		end
		local planTxt, powTxt = "-", "-"
		if G10.curvePlan and type(G10.curvePlan.x) == "number" then
			planTxt = string.format("%+.1f", G10.curvePlan.x)
			if type(G10.curvePlan.power) == "number" then powTxt = string.format("%.2f", G10.curvePlan.power) end
		end
		local lowTxt = "-"
		if Config.G10Curve and (tonumber(Config.G10Curve.Power) or 100) < 100 then
			lowTxt = "0"
			if (G10.curveCur and G10.curveCur.sentLow) or (G10.curveInfo and G10.curveInfo.sentLow)
				or (G10.curveLast and G10.curveLast.lowSent) then
				lowTxt = "1"
			end
		end
		local apis = G10.curveResolve and G10.curveResolve() or nil
		local names = {}
		if apis then
			if apis.dbgGet or apis.dbgGetAll then names[#names + 1] = "dbg" end
			if apis.guGet then names[#names + 1] = "gu" end
			if apis.gvGetAll then names[#names + 1] = "gv" end
			if apis.gc then names[#names + 1] = "gc" end
			if apis.hasGenv then names[#names + 1] = "genv" end
		end
		local apisTxt = #names > 0 and table.concat(names, ",") or "vazio"
		local tail = ""
		if info and info.yielded then tail = " yield" end
		return string.format("api=%s rec=%s nx=%s rel=%s bx=%s fx=%s plano=%s pow=%s low=%s apis=%s%s",
			api, recTxt, nxTxt, relTxt, bxTxt, fxTxt, planTxt, powTxt, lowTxt, apisTxt, tail)
	end

	function G10.curveHeldLow()
		local c = Config.G10Curve
		local pct = math.clamp(tonumber(c and c.Power) or 100, 25, 100)
		if pct >= 100 then return nil end
		local strikeMax = (G10.shot and G10.shot.StrikeMax) or 0.4
		return math.max(0.05, (pct / 100) * strikeMax)
	end

	function G10.curveCalc(cur, w, heldIn)
		local shot, cfg = G10.shot, G10.cfg or {}
		local cfgShot = cfg.Shot or {}
		if not (shot and type(shot.nudged) == "function") then return nil end
		local power = 1
		local held = tonumber(heldIn)
		if not held and type(w) == "table" then held = tonumber(w.held) end
		if held and type(shot.power) == "function" then
			local okP, p = pcall(shot.power, held)
			if okP and type(p) == "number" then power = p end
		end
		local reach = (cfgShot.CurveReach or 2) * shot.curveScale(power)
		if type(reach) ~= "number" or reach <= 0.01 then return nil end
		local R = ((cfg.Ball and cfg.Ball.Size) or 1.4) / 2
		local ax = cur.half - R - 0.25
		local s = (cur.bx >= 0) and 1 or -1
		local nx, ny
		local k = math.clamp((ax - s * cur.bx) / reach, 0, 1)
		if k >= 0.3 then
			nx, ny = s * k, 0 -- pro lado da mira, até a margem da trave
		else
			nx, ny = -s, 0 -- mira colada na trave (ou fora): curva pro centro
		end
		local fx, fy = shot.nudged(cur.bx, cur.by, nx, ny, power, cur.half)
		if type(fx) ~= "number" or type(fy) ~= "number" then return nil end
		return nx, ny, fx, fy
	end

	function G10.curveStart(ball, key)
		local st, arena = G10.state, G10.arena
		local w = ball.windup
		if not (st and arena and w and w.to) then return nil end
		local seat = nil
		pcall(function() seat = st.seatOf(w.target or ball.target) end)
		if not seat then
			local opp = 0
			pcall(function() opp = st.opponent() end)
			if opp and opp ~= 0 then pcall(function() seat = st.seatOf(opp) end) end
		end
		if not seat then return nil end
		local okL, bx, by = pcall(arena.toLocal, seat, w.to)
		if not okL or type(bx) ~= "number" or type(by) ~= "number" then return nil end
		local cfg = G10.cfg or {}
		local half = tonumber(seat.goalHalfWidth) or (cfg.Arena and cfg.Arena.GoalHalfWidth) or 13
		local cur = {
			key = key, ballId = ball.id,
			seat = seat, half = half, bx = bx, by = by,
			t0 = tonumber(w.t0) or 0, credit = tonumber(w.credit) or 0,
			sends = 0, lastC = -10, finalSent = false, yielded = false, confirmed = false,
		}
		if not G10.curveCalc(cur, w) then return nil end
		return cur
	end

	function G10.curveSend(cur, ball, w, nowC, withRelease, heldOverride)
		if not (G10.duel and type(G10.duel.FireServer) == "function" and w) then return end
		local nx, ny, fx, fy = G10.curveCalc(cur, w, heldOverride)
		if not nx then return end
		cur.nx, cur.ny, cur.fx, cur.fy = nx, ny, fx, fy
		cur.sends = (cur.sends or 0) + 1
		cur.lastC = nowC
		local okS = pcall(function()
			G10.duel:FireServer("nudge", { ball = ball.id, holdStart = ball.holdStart, x = nx, y = ny })
		end)
		if not okS then return end
		if withRelease then
			local strikeMax = (G10.shot and G10.shot.StrikeMax) or 0.4
			local held = tonumber(heldOverride) or tonumber(w.held) or strikeMax
			local okR = pcall(function()
				G10.duel:FireServer("release", { ball = ball.id, holdStart = ball.holdStart, held = held, x = nx, y = ny })
			end)
			if okR and heldOverride then
				cur.sentLow = true
				if G10.curveInfo and G10.curveInfo.key == cur.key then G10.curveInfo.sentLow = true end
			end
		end
	end

	function G10.tickCurve(nowSrv, nowC)
		local st = G10.state
		local c = Config.G10Curve
		if not (c and c.Enabled == true) then
			G10.curveKey, G10.curveCur = nil, nil
			return
		end
		if not (G10.ready and st and st.balls and st.role == "keeper" and st.phase == "play" and G10.duel and G10.arena) then
			G10.curveKey, G10.curveCur = nil, nil
			return
		end
		local ball = nil
		pcall(function() ball = st.myBall() end)
		if not ball or ball.phase ~= "windup" or not ball.windup then
			G10.curveKey, G10.curveCur = nil, nil
			return
		end
		local w = ball.windup
		local key = tostring(ball.id) .. ":" .. tostring(ball.holdStart)
		local heldCfg = G10.curveHeldLow()
		local lowPower = heldCfg ~= nil
		local info = G10.curveInfo
		local hasInfo = (info ~= nil and info.key == key)

		if key ~= G10.curveKey then
			G10.curveKey, G10.curveCur = nil, nil
			if G10.shootKey == key then return end -- chute do auto shoot: ele mesmo curva
			if hasInfo and not lowPower then return end -- injeção local no Control já cuida do nudge e do release
			local cur = G10.curveStart(ball, key)
			if not cur and hasInfo then
				-- injeção local já deu a mira (info); não depende do arena/w.to
				cur = {
					key = key, ballId = ball.id, t0 = tonumber(w.t0) or 0, credit = tonumber(w.credit) or 0,
					half = tonumber(info.half) or 13, bx = tonumber(info.bx) or 0, by = tonumber(info.by) or 0,
					sends = 0, lastC = -10, finalSent = false, yielded = false, confirmed = false,
				}
			end
			if not cur then return end
			if hasInfo then
				-- força baixa + injeção: a linha já sai com a curva injetada no press;
				-- o hub só entra com o release de held menor (power menor → mais curva)
				if type(info.bx) == "number" then cur.bx = info.bx end
				if type(info.by) == "number" then cur.by = info.by end
				if type(info.half) == "number" then cur.half = info.half end
				cur.mirror = true
				G10.curveKey, G10.curveCur = key, cur
				return
			end
			G10.curveKey, G10.curveCur = key, cur
			G10.curveSend(cur, ball, w, nowC, false)
			return
		end
		local cur = G10.curveCur
		if not cur or cur.yielded then return end
		if type(nowSrv) ~= "number" or nowSrv <= 0 then return end
		local t0 = tonumber(w.t0) or cur.t0
		if not t0 or t0 <= 0 then return end
		local credit = tonumber(w.credit) or cur.credit or 0
		local strikeMax = (G10.shot and G10.shot.StrikeMax) or 0.4
		local held = tonumber(w.held)
		-- força baixa: held = pct × StrikeMax (power = pct/100 → curveScale maior)
		local heldLow = nil
		if lowPower and not held then heldLow = heldCfg end
		local strike = strikeMax
		local strikeSrc = held or heldLow
		if strikeSrc and G10.shot and type(G10.shot.strikeAt) == "function" then
			local okS, s = pcall(G10.shot.strikeAt, strikeSrc)
			if okS and type(s) == "number" then strike = s end
		end
		local kickAt = t0 + credit + strike
		local autoAt = t0 + credit + math.max(strike, strikeMax) -- deadline do auto-kick sem release
		local lead = math.clamp(0.035 + credit, 0.035, 0.2)
		local finalAt = kickAt - lead

		if cur.mirror then
			-- injeção local: o Control já manda nudge com a nossa curva.
			-- com força baixa o hub bloqueia o release do Control (held cheio)
			-- já no começo do windup (rec.held) e manda o release dele com held
			-- menor perto do kick, antes do auto-kick. se o jogador arrastou o
			-- dedo (curva manual) devolve o release pro Control antes de sair.
			if not heldLow then return end
			local mi = G10.curveInfo
			if not (mi and mi.key == key) then
				cur.yielded = true
				return
			end
			if mi.yielded then
				if not cur.finalSent then
					if mi.ownHeld and G10.curveRec then pcall(function() G10.curveRec.held = nil end) end
					mi.ownHeld = false
					cur.yielded = true
				end
				return
			end
			local rec = G10.curveRec
			if rec and rec.held ~= nil and not mi.ownHeld and not cur.finalSent then
				cur.yielded = true -- o Control já soltou com held cheio antes do bloqueio
				return
			end
			if not cur.finalSent and rec and rec.held == nil and not mi.ownHeld then
				rec.held = heldLow
				mi.ownHeld = true
			end
			if not cur.finalSent and nowSrv >= finalAt and nowSrv < autoAt then
				cur.finalSent = true
				G10.curveSend(cur, ball, w, nowC, true, heldLow)
			end
			return
		end

		-- confere a linha atual: o server manda "line" {to, bend, held} a
		-- cada nudge/release
		local confirmed = false
		if w.to then
			local okL, lx, ly = pcall(G10.arena.toLocal, cur.seat, w.to)
			if okL and type(lx) == "number" then
				local sx = lx - cur.bx
				local sy = (ly or 0) - cur.by
				local dxE = (cur.fx or cur.bx) - cur.bx
				local dyE = (cur.fy or cur.by) - cur.by
				if math.abs(sx) < 0.15 and math.abs(sy) < 0.15 then
					confirmed = false -- linha reta (nudge zerado pelo release ou ainda não chegou)
				elseif math.abs(sx - dxE) <= math.max(0.3, 0.25 * math.abs(dxE)) and math.abs(sy - dyE) <= 0.35 then
					confirmed = true -- linha no alvo do nosso nudge
				else
					cur.confirmed = false
					cur.yielded = true -- outro nudge na linha (o jogador arrastou): deixa com ele
					return
				end
			end
		end
		cur.confirmed = confirmed
		if heldLow and not cur.finalSent and nowSrv >= finalAt and nowSrv < kickAt then
			cur.finalSent = true
			G10.curveSend(cur, ball, w, nowC, true, heldLow)
			return
		end
		if nowSrv >= kickAt - 0.025 then return end
		if not cur.finalSent and nowSrv >= finalAt then
			cur.finalSent = true
			G10.curveSend(cur, ball, w, nowC, not confirmed)
		elseif not confirmed and (cur.sends or 0) < 8 and (nowC - (cur.lastC or -10)) >= 0.11 then
			G10.curveSend(cur, ball, w, nowC, false)
		end
	end

	function G10.performSave(act, nowSrv)
		if G10.busy or G10.diving or G10.dive then return end
		local char = LocalPlayer.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if not (hrp and hum) then return end
		local st = G10.state
		local seat = nil
		pcall(function() seat = st.seatOf(st.myId) end)
		if not seat then return end
		G10.lastTryAt = os.clock()
		G10.savesN = G10.savesN + 1
		local kindTxt = (act.kind == "dive") and ((act.dirX or 0) < 0 and "mergulho esq" or "mergulho dir") or "pulo"
		G10.saveNote = string.format("%s (x=%.1f y=%.1f)", kindTxt, act.x or 0, act.y or 0)
		if G10.control and type(G10.control.save) == "function" then
			pcall(G10.startControlSave, act, seat, hrp, hum)
		elseif G10.vimReady() then
			pcall(G10.startVimSave, act, seat, hrp, hum)
		else
			pcall(G10.startFallback, act, seat, hrp, hum, nowSrv)
		end
	end

	-- caminho principal: chama o save() do próprio Control (mesmo caminho da tecla
	-- Space): ele lê Humanoid.MoveDirection · seat.right, roda startMove (PlatformStand
	-- + DuelInput "save" + checkCatch com o reach de mergulho) e volta sozinho.
	function G10.startControlSave(act, seat, hrp, hum)
		G10.busy = true
		local dirVec = Vector3.zero
		if act.kind == "dive" and (act.dirX or 0) ~= 0 then
			dirVec = seat.right * act.dirX
		end
		task.spawn(function()
			local ok = false
			local called, threw = false, false
			pcall(function()
				hum:Move(dirVec, false)
				task.wait() -- 1 frame pro MoveDirection refletir
				if hum.Parent == nil then return end
				hum:Move(dirVec, false)
				local ctl = G10.control
				if ctl and type(ctl.save) == "function" then
					called = true
					local okC = pcall(ctl.save)
					threw = not okC
					ok = (hum.PlatformStand == true)
				end
				hum:Move(Vector3.zero, false)
			end)
			if ok then
				G10.saveNote = G10.saveNote .. " · jogo"
				local tB = os.clock()
				while os.clock() - tB < 1.2 do
					if not hum or hum.Parent == nil or hum.PlatformStand ~= true then break end
					task.wait(0.03)
				end
				G10.busy = false
				G10.diveDoneAt = os.clock()
			elseif called and not threw then
				-- o save() do jogo existe e rodou, mas recusou (move ativo ou
				-- WhiffFreeze pos-pulo): não dá pra forçar por fora sem brigar
				-- com o estado do Control; só libera.
				G10.saveNote = G10.saveNote .. " · recusado"
				G10.busy = false
				G10.diveDoneAt = os.clock()
			else
				G10.busy = false
				if G10.vimReady() then
					pcall(G10.startVimSave, act, seat, hrp, hum)
				else
					pcall(G10.startFallback, act, seat, hrp, hum, serverNow())
				end
			end
		end)
	end

	function G10.startVimSave(act, seat, hrp, hum)
		G10.busy = true
		local dirVec = Vector3.zero
		if act.kind == "dive" and (act.dirX or 0) ~= 0 then
			dirVec = seat.right * act.dirX
		end
		task.spawn(function()
			local ok = false
			pcall(function()
				hum:Move(dirVec, false)
				task.wait()
				hum:Move(dirVec, false)
				G10.vim:SendKeyEvent(true, Enum.KeyCode.Space, false, game)
				task.wait(0.05)
				G10.vim:SendKeyEvent(false, Enum.KeyCode.Space, false, game)
				hum:Move(Vector3.zero, false)
				local tA = os.clock()
				while os.clock() - tA < 0.14 do
					if hum.PlatformStand == true then ok = true; break end
					task.wait(0.01)
				end
			end)
			if ok then
				G10.saveNote = G10.saveNote .. " · jogo"
				local tB = os.clock()
				while os.clock() - tB < 1.1 do
					if not hum or hum.Parent == nil or hum.PlatformStand ~= true then break end
					task.wait(0.03)
				end
				G10.busy = false
				G10.diveDoneAt = os.clock()
			else
				G10.busy = false
				pcall(G10.startFallback, act, seat, hrp, hum, serverNow())
			end
		end)
	end

	function G10.startFallback(act, seat, hrp, hum, nowSrv)
		local cfgK = (G10.cfg and G10.cfg.Keeper) or {}
		local arena = G10.arena
		if not (arena and G10.reach and hrp and hum and seat and G10.duel) then return end
		if G10.dive or G10.diving then return end
		local nowSrv2 = serverNow()
		if nowSrv2 <= 0 then nowSrv2 = nowSrv or 0 end
		local p = myPerson()
		local up = p.Up or 0
		local kind = act.kind or "jump"
		local dirX = act.dirX or 0
		if kind ~= "dive" then dirX = 0 end
		local p0 = hrp.Position
		local slide = act.slide or G10.slideTime()
		local x, y = act.x or 0, act.y or 0
		local diveTop = (cfgK.DiveReach or 5.2) + up
		local high = (kind == "dive") and (y > diveTop)
		local maxDist = cfgK.DiveDistance or 10
		local stop = maxDist
		if kind == "dive" then
			local ax = math.abs(x)
			if ax > 0 then
				local hands = high and (cfgK.HighDiveHands or 1.1) or (cfgK.DiveHands or 2.4)
				stop = math.clamp(ax - hands, cfgK.DiveMin or 1, maxDist)
			end
		end
		local lx, lz = seat.look.X, seat.look.Z
		local flat = Vector3.new(lx, 0, lz)
		local rot = CFrame.lookAt(Vector3.new(0, 0, 0), flat.Magnitude <= 1e-6 and Vector3.new(0, 0, -1) or flat.Unit)
		local p1 = p0
		if kind == "dive" and dirX ~= 0 then
			local okC, cp = pcall(arena.clampWorld, seat, p0 + seat.right * dirX * maxDist)
			if okC and cp then p1 = cp end
		end
		local endAt
		if kind == "dive" then
			endAt = nowSrv2 + slide + (cfgK.DownTime or 0.5)
		else
			endAt = nowSrv2 + (cfgK.JumpTime or 0.5)
		end
		pcall(function()
			G10.duel:FireServer("save", { kind = kind, dirX = dirX, t = nowSrv2 })
		end)
		pcall(function() hum.PlatformStand = true end)
		G10.dive = { kind = kind, dirX = dirX, p0 = p0, p1 = p1, stop = stop, slide = slide,
			t0 = nowSrv2, endAt = endAt, rot = rot, high = high, hrp = hrp, hum = hum }
		G10.diving = true
		G10.saveNote = G10.saveNote .. " · manual"
	end

	function G10.stepDive()
		local d = G10.dive
		if not d then return end
		local hrp, hum = d.hrp, d.hum
		if not (hrp and hrp.Parent and hum and hum.Parent) then
			G10.dive = nil
			G10.diving = false
			return
		end
		local nowSrv = serverNow()
		local cfgK = (G10.cfg and G10.cfg.Keeper) or {}
		if nowSrv >= d.endAt then
			pcall(function()
				local pos = hrp.Position
				hrp.CFrame = CFrame.new(Vector3.new(pos.X, d.p0.Y, pos.Z)) * d.rot
				hrp.AssemblyLinearVelocity = Vector3.zero
				hrp.AssemblyAngularVelocity = Vector3.zero
				hum.PlatformStand = false
			end)
			G10.dive = nil
			G10.diving = false
			G10.diveDoneAt = os.clock()
			return
		end
		local elapsed = nowSrv - d.t0
		local pos
		if d.kind == "dive" then
			pos = G10.reach.slidePosition(d.p0, d.p1, d.stop, elapsed, d.slide)
			if d.high and G10.reach.highLift and G10.reach.clock then
				local okL, lift = pcall(function()
					return G10.reach.highLift(G10.reach.clock(elapsed, d.slide))
				end)
				if okL and type(lift) == "number" then
					pos = pos + Vector3.new(0, lift, 0)
				end
			end
		else
			local u = math.clamp(elapsed / (cfgK.JumpTime or 0.5), 0, 1)
			pos = d.p0 + Vector3.new(0, (cfgK.JumpHeight or 1.4) * math.sin(math.pi * u), 0)
		end
		pcall(function()
			hrp.CFrame = CFrame.new(pos) * d.rot
			hrp.AssemblyLinearVelocity = Vector3.zero
			hrp.AssemblyAngularVelocity = Vector3.zero
		end)
	end

	function G10.oppModel(opp)
		local st = G10.state
		if not (st and st.keepers) then return nil end
		local k = st.keepers[opp]
		if not k then return nil end
		if k.kind ~= "bot" and k.userId then
			local pl = Players:GetPlayerByUserId(k.userId)
			if pl and pl.Character then return pl.Character end
		end
		if G10.view and G10.view.keeperModel then
			local ok, m = pcall(G10.view.keeperModel, opp)
			if ok and m then return m end
		end
		return nil
	end

	function G10.keeperState(opp, seat, nowSrv)
		local model = G10.oppModel(opp)
		if not model then return nil end
		local hrp = model:FindFirstChild("HumanoidRootPart")
		if not hrp then return nil end
		local lx, ly = G10.arena.toLocal(seat, hrp.Position)
		if G10.oppId == opp and G10.oppX ~= nil then
			local dt = nowSrv - (G10.oppT or nowSrv)
			if dt > 0.004 and dt < 0.6 then
				local v = (lx - G10.oppX) / dt
				G10.oppVx = (G10.oppVx or 0) * 0.5 + v * 0.5
			end
		else
			G10.oppVx = 0
			G10.oppBaseY = nil
		end
		G10.oppId, G10.oppX, G10.oppT = opp, lx, nowSrv
		if G10.oppBaseY == nil or ly < G10.oppBaseY - 0.3 then G10.oppBaseY = ly end
		local air = (ly - (G10.oppBaseY or ly)) > 0.5
		return { lx = lx, ly = ly, vx = G10.oppVx or 0, air = air }
	end

	function G10.pickAim(opp)
		local st, cfg, arena = G10.state, G10.cfg, G10.arena
		if not (st and cfg and arena) then return nil end
		local seat = nil
		pcall(function() seat = st.seatOf(opp) end)
		if not seat then return nil end
		local half = seat.goalHalfWidth or (cfg.Arena and cfg.Arena.GoalHalfWidth) or 13
		local gh = (cfg.Arena and cfg.Arena.GoalHeight) or 8.5
		local R = ((cfg.Ball and cfg.Ball.Size) or 1.4) / 2
		local margin = math.clamp(tonumber(Config.G10Shoot.Margin) or 0.8, 0.3, 3)
		local k = G10.keeperState(opp, seat, serverNow())
		local side
		if k then
			local lx, vx = k.lx or 0, k.vx or 0
			if math.abs(lx) > 1.2 then
				side = (lx > 0) and -1 or 1
			elseif math.abs(vx) > 4 then
				side = (vx > 0) and -1 or 1
			else
				side = (G10.lastSide == 1) and -1 or 1
				if math.abs(lx) > 0.4 and ((lx > 0) == (side > 0)) then side = -side end
			end
		else
			side = (G10.lastSide == 1) and -1 or 1
		end
		G10.lastSide = side
		local ax = math.min(half - R - margin, half - R - 0.2)
		if ax < 1 then ax = math.max(half - R - 0.2, 0.5) end
		local y
		if k and k.air then
			y = math.max(R + 0.35, 1.05)
		else
			y = math.min(gh - R - margin, gh - R - 0.2)
			if y < 1.5 then y = gh - R - 0.2 end
		end
		return { x = side * ax, y = y, side = side }
	end

	function G10.tickShoot(nowSrv, nowC)
		local st = G10.state
		local c = Config.G10Shoot
		if not (st and c and c.Enabled == true) then
			G10.shootStage = nil
			return
		end
		if st.role ~= "keeper" or st.phase ~= "play" or st.myKey == nil then
			G10.shootStage = nil
			return
		end
		local ball = nil
		pcall(function() ball = st.myBall() end)
		if not ball then
			if G10.shootStage and nowC - (G10.shootActAt or 0) > 2.5 then G10.shootStage = nil end
			return
		end
		local key = tostring(ball.id) .. ":" .. tostring(ball.holdStart)
		if G10.shootStage and G10.shootKey ~= key then G10.shootStage = nil end
		if G10.shootStage == nil then
			if ball.phase == "hold" and G10.shootKey ~= key then
				local delay = math.clamp(tonumber(c.Delay) or 0.25, 0, 2)
				local hs = tonumber(ball.holdStart) or 0
				local clk = tonumber(ball.clock) or 4
				if nowSrv >= hs + delay and nowSrv <= hs + clk - 0.9 then
					local opp = 0
					pcall(function() opp = st.opponent() end)
					if opp and opp ~= 0 then
						local act = G10.pickAim(opp)
						if act and G10.duel then
							G10.shootKey = key
							G10.shootStage = "windup"
							G10.shootOpp = opp
							G10.shootBase = act
							G10.shootKickAt = nowSrv
							G10.shootActAt = nowC
							G10.shootSeen = false
							G10.shotsN = G10.shotsN + 1
							G10.lastShotDesc = string.format("%s x=%.1f y=%.1f", (act.side > 0) and "dir" or "esq", act.x, act.y)
							G10.shootNote = "windup"
							pcall(function()
								G10.duel:FireServer("kick", { ball = ball.id, holdStart = ball.holdStart, target = opp, x = act.x, y = act.y })
							end)
						end
					end
				end
			end
			return
		end
		if G10.shootStage == "windup" then
			local w = ball.windup
			if ball.phase == "windup" and w then
				G10.shootSeen = true
				local strikeMax = (G10.shot and G10.shot.StrikeMax) or 0.4
				local t0 = tonumber(w.t0) or G10.shootKickAt or nowSrv
				local credit = tonumber(w.credit) or 0
				local relAt = t0 + credit + strikeMax
				local lead = math.clamp(0.03 + credit * 0.5, 0.03, 0.15)
				if nowSrv >= relAt - lead then
					local relX, relY = 0, 0
					if c.Swerve ~= false and G10.shootBase then
						local seat = nil
						pcall(function() seat = st.seatOf(G10.shootOpp) end)
						if seat then
							local k = G10.keeperState(G10.shootOpp, seat, nowSrv)
							if k then
								local bs = G10.shootBase.side or 0
								local commit = nil
								if math.abs(k.vx or 0) > 5 then
									commit = ((k.vx or 0) > 0) and 1 or -1
								elseif math.abs(k.lx or 0) > 2.5 then
									commit = ((k.lx or 0) > 0) and 1 or -1
								end
								if commit and commit == bs and bs ~= 0 then
									relX = -bs
								end
							end
						end
					end
					G10.shootStage = "released"
					G10.shootActAt = nowC
					G10.shootNote = "release"
					pcall(function()
						if relX ~= 0 or relY ~= 0 then
							G10.duel:FireServer("nudge", { ball = ball.id, holdStart = ball.holdStart, x = relX, y = relY })
						end
						G10.duel:FireServer("release", { ball = ball.id, holdStart = ball.holdStart, held = strikeMax, x = relX, y = relY })
					end)
				end
			elseif not G10.shootSeen and nowC - (G10.shootActAt or 0) > 1.0 then
				G10.shootStage = nil
				G10.shootNote = "kick recusado"
			end
		elseif G10.shootStage == "released" then
			if nowC - (G10.shootActAt or 0) > 2.5 then G10.shootStage = nil end
		end
	end

	local function trajGroup(bid)
		local g = G10.traj[bid]
		if g then return g end
		g = { lines = {}, mark = nil, used = 0 }
		for i = 1, 24 do
			local okL, ln = pcall(function() return Drawing.new("Line") end)
			if okL and ln then
				ln.Thickness = 2.4
				ln.Visible = false
				g.lines[i] = ln
			end
		end
		local okM, c = pcall(function() return Drawing.new("Circle") end)
		if okM and c then
			c.Thickness = 2.2
			c.Filled = false
			c.NumSides = 20
			c.Radius = 8
			c.Visible = false
			g.mark = c
		end
		G10.traj[bid] = g
		return g
	end

	function G10.hideTraj()
		for _, g in pairs(G10.traj) do
			for i = 1, #g.lines do
				local ln = g.lines[i]
				if ln then ln.Visible = false end
			end
			if g.mark then g.mark.Visible = false end
		end
	end

	function G10.drawTraj()
		if type(Drawing) ~= "table" or type(Drawing.new) ~= "function" then return end
		local st = G10.state
		local enabled = Config.G10Traj and Config.G10Traj.Enabled == true
		if not (enabled and G10.ready and st and st.balls and G10.ballPath and G10.volley and G10.arena) then
			G10.hideTraj()
			return
		end
		local mk = st.myKey
		if mk == nil then G10.hideTraj() return end
		local nowSrv = serverNow()
		local seen = {}
		for bid, ball in pairs(st.balls) do
			if ball.match == mk then
				local fn, n, markPos, col = nil, 0, nil, nil
				local incoming = false
				pcall(function() incoming = st.onMySide(ball.target) == true end)
				if ball.phase == "flight" and ball.planKind == "kick" and ball.plan and ball.plan.from and ball.plan.to then
					local plan = ball.plan
					local tA = math.max(nowSrv, plan.t0 or nowSrv)
					local tB = (plan.t0 or nowSrv) + (plan.flight or 0)
					if tB > nowSrv - 0.05 then
						fn = function(u)
							return G10.ballPath.positionAt(plan, tA + (tB - tA) * u)
						end
						n = 22
						markPos = plan.to
						col = incoming and Color3.fromRGB(255, 236, 60) or Color3.fromRGB(0, 224, 255)
					end
				elseif ball.phase == "windup" and ball.windup and ball.windup.from and ball.windup.to then
					local w = ball.windup
					local okL, lineFn = pcall(G10.volley.line, w.from, w.to, w.bend)
					if okL and type(lineFn) == "function" then
						fn = lineFn
						n = 18
						markPos = w.to
						col = incoming and Color3.fromRGB(255, 160, 30) or Color3.fromRGB(255, 85, 235)
					end
				end
				if fn then
					seen[bid] = true
					local g = trajGroup(bid)
					g.used = 0
					local prev = nil
					for i = 0, n do
						local okP, p = pcall(fn, i / n)
						if okP and p then
							local sp, okS = worldToScreen(p, false)
							if okS and sp and prev then
								g.used = g.used + 1
								local ln = g.lines[g.used]
								if ln then
									ln.From = toDraw(prev)
									ln.To = toDraw(sp)
									ln.Color = col
									ln.Visible = true
								end
							end
							prev = (okS and sp) or nil
						else
							prev = nil
						end
					end
					for i = g.used + 1, #g.lines do
						local ln = g.lines[i]
						if ln then ln.Visible = false end
					end
					if g.mark then
						if markPos then
							local sp, okS = worldToScreen(markPos, false)
							if okS and sp then
								g.mark.Position = toDraw(sp)
								g.mark.Color = col
								g.mark.Visible = true
							else
								g.mark.Visible = false
							end
						else
							g.mark.Visible = false
						end
					end
				end
			end
		end
		for bid, g in pairs(G10.traj) do
			if not seen[bid] then
				for i = 1, #g.lines do
					local ln = g.lines[i]
					if ln then ln.Visible = false end
				end
				if g.mark then g.mark.Visible = false end
			end
		end
	end

	function G10.isEnemy(player, teamCheck)
		local st = G10.state
		if not (st and st.keepers and st.opponent) then return false end
		local opp = 0
		pcall(function() opp = st.opponent() end)
		if not opp or opp == 0 then return false end
		local k = st.keepers[opp]
		if not k then return false end
		return (k.userId ~= nil and player ~= nil and player.UserId == k.userId)
	end

	function G10.onFrame(now)
		if G10.dive then pcall(G10.stepDive) end
		pcall(G10.drawTraj)
	end

	-- ── só contra bot (partida real) ──
	-- (temInimigo, temHumano): olha o ring da minha sala; inimigo = outro
	-- keeper do mesmo pitch fora do meu lado (seat diferente).
	function G10.botEnemyHuman()
		local st = G10.state
		if not (st and st.myKey ~= nil) then return false, false end
		local ring, keepers = st.ring, st.keepers
		if type(ring) ~= "table" or type(keepers) ~= "table" then return false, false end
		local hasEnemy, human = false, false
		for _, id in ipairs(ring) do
			local k = keepers[id]
			if id ~= st.myId and k and (tonumber(k.seat) or 0) > 0
				and not (st.onMySide and st.onMySide(id)) then
				hasEnemy = true
				if k.kind == "human" then human = true end
			end
		end
		return hasEnemy, human
	end

	function G10.tickBot(nowSrv, nowC)
		local c = Config.G10Bot
		if not (c and c.Enabled == true) then
			G10.botKey = nil
			return
		end
		local st, duel = G10.state, G10.duel
		if not (st and duel) then return end

		if st.myKey ~= nil then
			G10.botAt = -10
			-- loading (antes da partida começar): veio humano? sai e re-enfileira
			if st.phase == "loading" and st.readyCheck ~= nil and G10.botKey ~= st.myKey
				and st.inRanked ~= true and st.tutorial ~= true
				and (tonumber(st.practice) or 0) == 0 and st.cupMatch == nil then
				local hasEnemy, human = G10.botEnemyHuman()
				if hasEnemy and human then
					G10.botKey = st.myKey
					local token = st.readyCheck.token
					pcall(function() duel:FireServer("leave", { readyToken = token }) end)
					G10.botWait = nowC + 3.5 + math.random() * 2.5
				end
			end
			return
		end
		G10.botKey = nil

		-- lobby: auto-fila 1v1 quando livre (mesmas travas do pad do lobby)
		if nowC < (G10.botWait or 0) then return end
		if st.menuOpen == true or st.sideDrawer ~= nil or st.guide == true or st.guideHold == true then return end
		if st.watch ~= nil or st.rankedSearch ~= nil or st.cupMatch ~= nil then return end
		local teamBusy, partyNow = false, nil
		if st.teamBusy then pcall(function() teamBusy = st.teamBusy() == true end) end
		if teamBusy then return end
		if st.partyNow then pcall(function() partyNow = st.partyNow() end) end
		if partyNow ~= nil then return end
		local loaded, firstKit, queued = nil, nil, nil
		pcall(function()
			loaded = LocalPlayer:GetAttribute("ProgressLoaded")
			firstKit = LocalPlayer:GetAttribute("FirstKit")
			queued = LocalPlayer:GetAttribute("PlayQueued")
		end)
		if loaded ~= true or firstKit == true or queued == true then return end
		if nowC - (G10.botAt or -10) < 2.0 then return end
		G10.botAt = nowC
		pcall(function()
			duel:FireServer("play", { mode = "1v1", partner = 0, third = 0 })
		end)
	end

	function G10.tick()
		if not G10.ready then
			if not G10.ensure() then return end
		elseif not (G10.duel and G10.duel.Parent and G10.state) then
			G10.ready = false
			return
		end
		pcall(G10.syncReach)
		local nowSrv = serverNow()
		if nowSrv > 0 then
			local nowC = os.clock()
			pcall(G10.maybeSave, nowSrv)
			pcall(G10.tickShoot, nowSrv, nowC)
			pcall(G10.tickCurve, nowSrv, nowC)
			pcall(G10.tickBot, nowSrv, nowC)
		end
	end

	function G10.shutdown()
		G10.dead = true
		G10.botKey, G10.botAt, G10.botWait = nil, -10, 0
		G10.curveKey, G10.curveCur = nil, nil
		G10.curvePlan, G10.curveLast, G10.curveGcRec = nil, nil, nil
		if G10.curveConn then pcall(function() G10.curveConn:Disconnect() end) end
		G10.curveConn = nil
		pcall(G10.curveLocalRestore)
		if G10.reachDebug and G10.reachDebug.on == true then pcall(G10.reachDebug.set, false) end
		local d = G10.dive
		G10.dive = nil
		G10.diving = false
		if d then
			pcall(function() if d.hum then d.hum.PlatformStand = false end end)
		end
		for _, g in pairs(G10.traj) do
			for i = 1, #g.lines do
				local ln = g.lines[i]
				if ln then pcall(function() ln:Remove() end) end
			end
			if g.mark then pcall(function() g.mark:Remove() end) end
		end
		G10.traj = {}
	end

	_G.__NyxG10 = G10

	task.spawn(function()
		while not G10.dead do
			pcall(G10.tick)
			local busy = G10.diving or G10.dive ~= nil or not G10.ready
				or (Config.G10Save and Config.G10Save.Enabled == true)
				or (Config.G10Shoot and Config.G10Shoot.Enabled == true)
				or (Config.G10Reach and Config.G10Reach.Show == true)
				or (Config.G10Curve and Config.G10Curve.Enabled == true)
				or (Config.G10Bot and Config.G10Bot.Enabled == true)
				or (Config.G10Traj and Config.G10Traj.Enabled == true)
			task.wait(busy and 0.02 or 0.2)
		end
	end)
end)()

--══════════════════════════════════════════════════════════════════════
--  G11 · Exam Anomalies (placeId 70697128737899)
--
--  ESP anomalias:
--    Cada aluno é um Model "<cadeira>_Student" em workspace.Students_<hall>;
--    a cadeira (<hall>/Seats/<cadeira>/SeatAnchor) tem atributo "Anomaly"
--    (id do AnomalyDefs) e "State" (seated/hit/caught/gone). Hob = atributo
--    EA_HobStudent no SeatAnchor. Desenho: só o contorno do Highlight
--    (sempre por cima, sem preenchimento e sem etiqueta/texto).
--
--  Auto run do RedEye (fase "MissingPeriod" — a corrida do bicho):
--    RemoteEvent ReplicatedStorage.EA_RedEye. Args (token, msg, ...):
--      begin(token, startAt, objs, ids, speed, cf, gate, kind, lesson, seed)
--        objs = { {d, lane=1..3, vault="jump"|"slide", pit, lamp, dodge, ...} }
--      tick(rows, stamp, slowAt, slowPaid, jumpSlow)
--        rows[slot] = { [1]=x, [2]=d, [3]=seq, [4]=caught, [5]=lost, [6]=reqD,
--                       [7]=baseX, [8]=..., [9]=srvJumpAt, [10]=shiftAck,
--                       [11],[12]=x limites, [13]=grip, [14]=gripTaps,
--                       [15]=handDone, [16]=fim, [19]=slowPaid, [20]=passedHand }
--      end / portal (fim), depart / close (saiu), challenge / stance (duelo).
--    Distância local = rows[slot][2] + speed * clamp(elapsed - stamp - row[19],
--    0, 1.2) (igual ao predictRunner do client; presa no grip).
--    Janelas do client (feel):
--      · jump: ok se jumpClock >= 0 e elapsed - jumpClock + (d - pos)/speed
--        ∈ [-0.12, 0.86] → pula ~0.62 s antes da linha; gate em d + 1.4.
--        Novo pulo só depois de jumpAt + airTime(0.575).
--      · slide: ok se elapsed - lastDuck <= 2.2 → agacha ~0.55 s antes da
--        linha; gate em d - 0.8; slide ZERA o jumpClock (não agachar entre
--        um pulo e o gate dele). Tecla de slide só existe em act >= 2
--        (speed >= 26).
--      · linha sem vault (lane/pit/lamp/dodge): bate se |x - laneX| < 4.1 E
--        |wish - laneX| < 4.65 → troca de pista antes (gate em d - 7; pit
--        em d - 4.4). Plano: pista vizinha com maior folga, caminho de 2
--        passos só se a pista do meio der tempo de sair.
--      · grip (act 2): row[13] > 0 e não passou → 3x push (presses 1..3,
--        >= 0.067 s entre cada), depois handDone segura +0.5 s.
--    Ações = tecla sintética no InputBegan do jogo (VirtualInputManager ou
--    keypress do executor: Space = pulo, C = slide, A/D = pista, W = push)
--    pra manter o estado local do client coerente (jumpClock/lastDuck/wish);
--    se a tecla não chegar no server (sem eco em row[6]/row[9]/row[10]/
--    row[14] no tick seguinte) cai pro FireServer direto: (token, "jump"|
--    "slide"|"push", ..., now) e (token, dir, shiftId, now) +
--    (token, dir, nil, now); now = workspace:GetServerTimeNow().
--    Nada de hook: só listener no OnClientEvent + FireServer/teclas.
--══════════════════════════════════════════════════════════════════════
;(function()
	if not NYX_IS_G11 then return end

	local KC_A     = Enum.KeyCode.A
	local KC_D     = Enum.KeyCode.D
	local KC_SPACE = Enum.KeyCode.Space
	local KC_C     = Enum.KeyCode.C
	local KC_W     = Enum.KeyCode.W

	local G11 = {
		dead = false,
		remote = nil,
		conn = nil,
		-- estado da corrida
		active = false,
		ended = false,
		duel = false,
		token = nil,
		startAt = 0,
		gate = 9.8,
		speed = 24,
		kind = nil,
		objs = nil,
		ids = nil,
		slot = 1,
		rows = nil,
		stamp = 0,
		slowAt = nil,
		slowPaid = 0,
		jumpSlow = false,
		tickSeq = 0,
		tickInt = nil,
		lastTickAt = nil,
		wish = nil,
		shiftId = 0,
		jumpAt = -100,
		slideAt = -100,
		shoveAt = -100,
		lastShiftAt = -100,
		lastJumpD = nil,
		lastSlideD = nil,
		-- grip (mão)
		gripKey = nil,
		gripSince = nil,
		handDone = nil,
		presses = 0,
		-- teclado: nil = testando, "keys" = tecla sintética ok, "direct" = FireServer
		keyMode = nil,
		vim = nil,
		vq = {},
		vqPush = false,
		-- ESP
		esp = {},
		espN = 0,
		espAt = 0,
		espGlobalAt = 0,
		espLogAt = -100,
		espStatus = nil,
		espErr = nil,
		hlErrShown = nil,
	}

	-- ── ESP anomalias ─────────────────────────────────────────────────
	-- Estrutura do jogo (dump/Seats.lua):
	--   workspace.Students_<hall>/<cadeira>_Student (Model do aluno)
	--   workspace.ExamHalls/<hall>/Seats/<cadeira>/SeatAnchor (BasePart com
	--   atributos Student/Anomaly/AnomalyParams/State/Seed/EA_HobStudent).
	-- O scan normal vai pasta Students_* -> hall -> Seats -> ancora ->
	-- modelo; se nao achar nada, um scan global lento (a cada 3 s) pega
	-- qualquer BasePart do workspace com Anomaly/EA_HobStudent (cobre hall
	-- clonado/movido e o Hob). Status do scan vai pra G11.espStatus (a UI
	-- mostra uma linha pequena embaixo dos toggles).
	local ESP_LINE = Color3.fromRGB(255, 226, 70)

	local function findHall(name)
		local ws = workspace
		local eh = ws:FindFirstChild("ExamHalls")
		if eh then
			local h = eh:FindFirstChild(name)
			if h then return h end
		end
		local b = ws:FindFirstChild("Build")
		if b then
			local h = b:FindFirstChild(name)
			if h then return h end
		end
		local ok, h = pcall(function() return ws:FindFirstChild(name, true) end)
		if ok then return h end
		return nil
	end

	-- ancora de cadeira: nome SeatAnchor, Hook=="SeatAnchor" ou attr Student
	local function isAnchorPart(p)
		if not p:IsA("BasePart") then return false end
		if p.Name == "SeatAnchor" then return true end
		local ok, v = pcall(function() return p:GetAttribute("Hook") end)
		if ok and v == "SeatAnchor" then return true end
		local ok2, s = pcall(function() return p:GetAttribute("Student") end)
		return ok2 and s ~= nil
	end

	local function anchorOf(seat)
		local a = seat:FindFirstChild("SeatAnchor")
		if a and a:IsA("BasePart") then return a end
		if seat:IsA("BasePart") and isAnchorPart(seat) then return seat end
		local ok, list = pcall(function() return seat:GetDescendants() end)
		if ok and type(list) == "table" then
			for _, d in ipairs(list) do
				if isAnchorPart(d) then return d end
			end
		end
		return nil
	end

	-- nil se a cadeira nao tem anomalia ativa; senao { id, hob }
	local function anchorAnomaly(anchor)
		local okA, anom = pcall(function() return anchor:GetAttribute("Anomaly") end)
		local okH, hob = pcall(function() return anchor:GetAttribute("EA_HobStudent") end)
		local hasAnom = okA and type(anom) == "string" and anom ~= ""
		local isHob = okH and hob ~= nil and hob ~= false
		if not hasAnom and not isHob then return nil end
		local okS, st = pcall(function() return anchor:GetAttribute("State") end)
		if okS and (st == "caught" or st == "gone") then return nil end
		return { id = hasAnom and anom or "Hob", hob = isHob }
	end

	-- modelo do aluno: "<cadeira>_Student" em Students_<hall> (o jogo nomeia
	-- com anchor.Parent.Name .. "_Student"); Hob cai pro workspace.HobStudent
	local function studentModel(anchor, seat, folder, info)
		local name1 = nil
		if anchor ~= seat and anchor.Parent then
			name1 = anchor.Parent.Name .. "_Student"
		elseif seat then
			name1 = seat.Name .. "_Student"
		end
		local model = name1 and folder:FindFirstChild(name1) or nil
		if not model and seat and (seat.Name .. "_Student") ~= name1 then
			model = folder:FindFirstChild(seat.Name .. "_Student")
		end
		if not model and info.hob then
			local hf = workspace:FindFirstChild("HobStudent")
			if hf then model = hf:FindFirstChild("Hob") or hf end
		end
		return model
	end

	function G11.scanAnomalies()
		local targets = {}
		local diag = { pastas = 0, halls = 0, cadeiras = 0, anom = 0, hob = 0, semModelo = 0 }
		for _, f in ipairs(workspace:GetChildren()) do
			local nm = f.Name
			if nm:sub(1, 9) == "Students_" and #nm > 9 then
				diag.pastas = diag.pastas + 1
				local hall = findHall(nm:sub(10))
				if hall then
					diag.halls = diag.halls + 1
					local seats = hall:FindFirstChild("Seats")
					if seats then
						for _, seat in ipairs(seats:GetChildren()) do
							local anchor = anchorOf(seat)
							if anchor then
								diag.cadeiras = diag.cadeiras + 1
								local info = anchorAnomaly(anchor)
								if info then
									if info.id == "Hob" then diag.hob = diag.hob + 1 else diag.anom = diag.anom + 1 end
									local model = studentModel(anchor, seat, f, info)
									if model then
										targets[anchor] = { id = info.id, model = model, anchor = anchor }
									else
										diag.semModelo = diag.semModelo + 1
									end
								end
							end
						end
					end
				end
			end
		end
		return targets, diag
	end

	function G11.scanAnomaliesGlobal()
		local targets = {}
		local diag = { anom = 0, semModelo = 0, glob = 0 }
		local ok, list = pcall(function() return workspace:GetDescendants() end)
		if not ok or type(list) ~= "table" then return targets, diag end
		diag.glob = #list
		for _, d in ipairs(list) do
			if d:IsA("BasePart") then
				local info = anchorAnomaly(d)
				if info then
					diag.anom = diag.anom + 1
					local p = d.Parent
					local folder = nil
					if p and p.Parent and p.Parent.Parent then
						folder = workspace:FindFirstChild("Students_" .. p.Parent.Parent.Name)
					end
					local model = (p and folder) and folder:FindFirstChild(p.Name .. "_Student") or nil
					if not model and info.hob then
						local hf = workspace:FindFirstChild("HobStudent")
						if hf then model = hf:FindFirstChild("Hob") or hf end
					end
					if model then
						targets[d] = { id = info.id, model = model, anchor = d }
					else
						diag.semModelo = diag.semModelo + 1
					end
				end
			end
		end
		return targets, diag
	end

	function G11.makeEsp(t)
		local rec = { model = t.model, anchor = t.anchor, hl = nil, hlKind = nil, hlErr = nil }
		-- só o contorno: Highlight sempre por cima, SEM preenchimento
		-- (FillTransparency = 1) e SEM etiqueta/texto.
		-- Props VALIDAS do Highlight (API Roblox): Adornee, DepthMode,
		-- Enabled, FillColor, FillTransparency, OutlineColor,
		-- OutlineTransparency. NAO existe OutlineSize. Cada prop num pcall
		-- proprio pra uma prop invalida nunca derrubar o Highlight.
		local okNew, obj = pcall(Instance.new, "Highlight")
		if okNew and obj ~= nil then
			local errs = {}
			local essFail = false
			local function setp(k, fn, essential)
				local ok2, e = pcall(fn)
				if not ok2 then
					errs[#errs + 1] = k .. ": " .. tostring(e)
					if essential then essFail = true end
				end
			end
			setp("Name", function() obj.Name = "NyxAnomHL" end)
			setp("Adornee", function() obj.Adornee = t.model end, true)
			setp("FillTransparency", function() obj.FillTransparency = 1 end)
			setp("OutlineColor", function() obj.OutlineColor = ESP_LINE end)
			setp("OutlineTransparency", function() obj.OutlineTransparency = 0 end)
			setp("DepthMode", function() obj.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop end)
			setp("Enabled", function() obj.Enabled = true end)
			setp("Parent", function() obj.Parent = t.model end, true)
			if #errs > 0 then rec.hlErr = table.concat(errs, " | ") end
			if not essFail then
				rec.hl = obj
				rec.hlKind = "Highlight"
			else
				pcall(function() obj:Destroy() end)
				rec.hlErr = (rec.hlErr and (rec.hlErr .. " | ") or "") .. "falhou Adornee/Parent"
			end
		else
			rec.hlErr = "Instance.new(Highlight): " .. tostring(obj)
		end
		-- fallback so se o Highlight falhou de verdade (executor sem Highlight)
		if not rec.hl then
			pcall(function()
				local sb = Instance.new("SelectionBox")
				sb.Name = "NyxAnomHL"
				sb.Adornee = t.model
				sb.Color3 = ESP_LINE
				sb.LineThickness = 0.06
				sb.Parent = t.model
				rec.hl = sb
				rec.hlKind = "SelectionBox"
			end)
		end
		if not rec.hl then return nil end
		return rec
	end

	function G11.clearEsp()
		for k, rec in pairs(G11.esp) do
			if rec.hl then pcall(function() rec.hl:Destroy() end) end
			G11.esp[k] = nil
		end
		G11.espN = 0
	end

	-- ESP ligado: pelo toggle da aba Anomalias OU por qualquer opcao marcada
	-- no dropdown da aba ESP do hub (Highlight/Box/Tracer) — nos dois casos
	-- o aluno anomalo ganha o Highlight (contorno).
	local function espWanted()
		if Config.G11Anom and Config.G11Anom.Enabled == true then return true end
		local e = Config.ESP
		if e and (e.Highlight == true or e.Box == true or e.Tracer == true) then return true end
		return false
	end

	function G11.tickEsp(now)
		if not espWanted() then
			if (G11.espN or 0) > 0 or G11.espStatus ~= nil then G11.clearEsp() end
			G11.espStatus = nil
			G11.espAt = 0
			return
		end
		if now < (G11.espAt or 0) then return end
		G11.espAt = now + 0.35
		local ok, targets, diag = pcall(G11.scanAnomalies)
		if not ok or type(targets) ~= "table" then
			G11.espErr = tostring(targets)
			targets, diag = {}, nil
		else
			G11.espErr = nil
		end
		local globalUsed = false
		if next(targets) == nil and now >= (G11.espGlobalAt or 0) then
			G11.espGlobalAt = now + 3
			local ok2, tg, dg = pcall(G11.scanAnomaliesGlobal)
			if ok2 and type(tg) == "table" and next(tg) ~= nil then
				targets, diag, globalUsed = tg, dg, true
			end
		end
		-- limpa o que nao existe mais / trocou de model
		for anchor, rec in pairs(G11.esp) do
			local t = targets[anchor]
			if not t or t.model ~= rec.model then
				if rec.hl then pcall(function() rec.hl:Destroy() end) end
				G11.esp[anchor] = nil
			end
		end
		local n = 0
		local boxFallback = false
		for anchor, t in pairs(targets) do
			local rec = G11.esp[anchor]
			if not rec then
				rec = G11.makeEsp(t)
				if rec then
					G11.esp[anchor] = rec
					if rec.hlErr and rec.hlErr ~= (G11.hlErrShown or "") then
						G11.hlErrShown = rec.hlErr
						pcall(function() print("[NyxG11] ESP highlight: " .. rec.hlErr) end)
					end
				end
			end
			if rec then
				n = n + 1
				if rec.hlKind == "SelectionBox" then boxFallback = true end
			end
		end
		G11.espN = n
		local st
		if n > 0 then
			st = (n == 1 and "1 anomalia destacada" or (n .. " anomalias destacadas"))
			if globalUsed then st = st .. " (busca global)" end
			if boxFallback then st = st .. " · Highlight indisponivel, usando caixa" end
		elseif G11.espErr then
			st = "erro no scan: " .. G11.espErr
		elseif not diag or diag.pastas == 0 then
			st = "sem alunos no workspace — o ESP so acha durante a prova"
		elseif diag.halls == 0 then
			st = "pasta Students_* sem hall correspondente"
		elseif diag.cadeiras == 0 then
			st = "hall sem cadeiras (Seats/SeatAnchor)"
		elseif (diag.anom + diag.hob) == 0 then
			st = "nenhuma anomalia marcada nas " .. diag.cadeiras .. " cadeiras"
		else
			st = (diag.anom + diag.hob) .. " anomalia(s) sem modelo de aluno"
		end
		if st ~= G11.espStatus then
			G11.espStatus = st
			if now >= (G11.espLogAt or 0) then
				G11.espLogAt = now + 2
				pcall(function() print("[NyxG11] ESP: " .. tostring(st)) end)
			end
		end
	end

	-- ── teclado sintético (InputBegan do client) ──────────────────────
	local function getSender()
		if G11.vim == nil then
			local ok, s = pcall(function() return game:GetService("VirtualInputManager") end)
			if ok and s and type(s.SendKeyEvent) == "function" then
				G11.vim = s
			elseif type(rawget(_G, "keypress")) == "function" then
				G11.vim = "kp"
			else
				G11.vim = false
			end
		end
		if G11.vim == false then return nil end
		return G11.vim
	end

	local function sendKey(kc)
		local v = getSender()
		if not v then return false end
		if v == "kp" then
			local kp = rawget(_G, "keypress")
			local ok = pcall(kp, kc.Value)
			if not ok then return false end
			local kr = rawget(_G, "keyrelease")
			if type(kr) == "function" then pcall(kr, kc.Value) end
			return true
		end
		local ok = pcall(function() v:SendKeyEvent(true, kc, false, false) end)
		if not ok then ok = pcall(function() v:SendKeyEvent(true, kc, false, game) end) end
		if not ok then return false end
		local ok2 = pcall(function() v:SendKeyEvent(false, kc, false, false) end)
		if not ok2 then pcall(function() v:SendKeyEvent(false, kc, false, game) end) end
		return true
	end

	-- ── RedEye: listener + autopilot ──────────────────────────────────
	function G11.bind()
		if G11.conn then return end
		local rs = game:GetService("ReplicatedStorage")
		local r = rs:FindFirstChild("EA_RedEye")
		if not r then return end
		G11.remote = r
		G11.conn = r.OnClientEvent:Connect(function(token, msg, ...)
			pcall(G11.onEvent, token, msg, ...)
		end)
	end

	function G11.onEvent(token, msg, ...)
		if type(msg) ~= "string" then return end
		if msg == "begin" then
			local startAt, objs, ids, speed, cf, gate, kind, lesson, seed = ...
			if type(objs) ~= "table" or type(ids) ~= "table" then return end
			G11.active = true
			G11.ended = false
			G11.duel = false
			G11.token = token
			G11.startAt = tonumber(startAt) or workspace:GetServerTimeNow()
			G11.objs = objs
			G11.ids = ids
			G11.speed = tonumber(speed) or 24
			G11.gate = tonumber(gate) or 9.8
			G11.kind = kind
			G11.rows = nil
			G11.stamp = 0
			G11.tickSeq = 0
			G11.tickInt = nil
			G11.lastTickAt = nil
			G11.slowAt, G11.slowPaid, G11.jumpSlow = nil, 0, false
			G11.slot = table.find(ids, LocalPlayer.UserId) or 1
			G11.wish = nil
			G11.shiftId = 0
			G11.jumpAt, G11.slideAt, G11.shoveAt, G11.lastShiftAt = -100, -100, -100, -100
			G11.lastJumpD, G11.lastSlideD = nil, nil
			G11.gripKey, G11.gripSince, G11.handDone, G11.presses = nil, nil, nil, 0
			G11.vq = {}
			G11.vqPush = false
			G11.keyMode = nil
			return
		end
		if G11.token == nil or token ~= G11.token then return end
		if msg == "tick" then
			local rows, stamp, slowAt, slowPaid, jumpSlow = ...
			if type(rows) ~= "table" then return end
			G11.rows = rows
			G11.stamp = tonumber(stamp) or 0
			G11.slowAt = slowAt
			G11.slowPaid = tonumber(slowPaid) or 0
			G11.jumpSlow = jumpSlow == true
			G11.tickSeq = (G11.tickSeq or 0) + 1
			local nw = workspace:GetServerTimeNow()
			if G11.lastTickAt then
				local dti = nw - G11.lastTickAt
				if dti > 0 and dti < 5 then
					if G11.tickInt then G11.tickInt = G11.tickInt * 0.6 + dti * 0.4 else G11.tickInt = dti end
				end
			end
			G11.lastTickAt = nw
		elseif msg == "challenge" or msg == "stance" then
			G11.duel = true
		elseif msg == "end" or msg == "portal" then
			G11.ended = true
			G11.active = false
		elseif msg == "depart" or msg == "close" then
			G11.active = false
		end
	end

	-- elapsed "ajustado" igual ao client (slowPaid + curva do jumpSlow)
	function G11.adjElapsed(now)
		local e = now - (G11.startAt or 0)
		local t = e - (G11.slowPaid or 0)
		if G11.slowAt then
			local dur = G11.jumpSlow and 0.55 or 0.64
			local amt = G11.jumpSlow and 0.1925 or 0.128
			local x = (e - G11.slowAt) / dur
			if x < 0 then x = 0 elseif x > 1 then x = 1 end
			t = t - amt * x * x * (3 - 2 * x)
		end
		return t
	end

	-- distância do runner local (predictRunner do client)
	function G11.dist(now)
		local row = G11.rows and G11.rows[G11.slot]
		if not row then
			local e = now - (G11.startAt or 0)
			if e <= (G11.gate or 9.8) then return 0 end
			return (G11.speed or 24) * (e - (G11.gate or 9.8))
		end
		local d0 = tonumber(row[2]) or 0
		if (tonumber(row[13]) or 0) > 0 then return d0 end
		if row[4] or row[16] or d0 == 0 then return d0 end
		local dt = G11.adjElapsed(now) - (G11.stamp or 0)
		if dt < 0 then dt = 0 elseif dt > 1.2 then dt = 1.2 end
		local sp = tonumber(row[19]) or 0
		if sp > 0 then dt = dt - sp end
		if dt < 0 then dt = 0 end
		return d0 + (G11.speed or 24) * dt
	end

	-- troca de pista direto no remote (fallback quando a tecla não chega)
	function G11.fireShiftDirect(dir, base, now)
		local r = G11.remote
		local token = G11.token
		if not r or not r.Parent or token == nil then return false end
		local row = G11.rows and G11.rows[G11.slot]
		if now < (G11.startAt or 0) + (G11.gate or 9.8) - 0.5 then return false end
		if row and (tonumber(row[2]) or 0) >= 558 then return false end
		if base == nil then
			base = G11.wish
			if base == nil then
				local b = row and tonumber(row[7])
				if not b then
					local xr = row and tonumber(row[1]) or 0
					b = math.floor(xr / 9 + 0.5) * 9
				end
				base = b
			end
		end
		local ack = 0
		if row then ack = tonumber(row[10]) or 0 end
		if (G11.shiftId or 0) < ack then G11.shiftId = ack end
		G11.shiftId = (G11.shiftId or 0) + 1
		local w = base + dir * 9
		if w < -9 then w = -9 elseif w > 9 then w = 9 end
		G11.wish = w
		local ok = pcall(function() r:FireServer(token, dir, G11.shiftId, now) end)
		pcall(function() r:FireServer(token, dir, nil, workspace:GetServerTimeNow()) end)
		return ok
	end

	-- confere se a última tecla chegou no server (eco no tick); se não, cai
	-- pro FireServer direto e repete a ação
	function G11.checkVreq(now, elapsed, row)
		local q = G11.vq
		if #q == 0 then return end
		local r6 = row and tonumber(row[6]) or nil
		local r9 = row and tonumber(row[9]) or nil
		local r10 = row and tonumber(row[10]) or 0
		local r14 = row and tonumber(row[14]) or 0
		local seqNow = G11.tickSeq or 0
		local hard = 0.42
		local ti = G11.tickInt or 0
		if ti > 0.08 then
			hard = ti * 2.2
			if hard < 0.42 then hard = 0.42 elseif hard > 0.9 then hard = 0.9 end
		end
		local i = 1
		while i <= #q do
			local vr = q[i]
			local ok
			if vr.kind == "shift" then
				ok = r10 > (vr.prevAck or 0)
			elseif vr.kind == "push" then
				ok = r14 > (vr.prev14 or 0)
			elseif vr.kind == "jump" then
				ok = (r6 ~= nil and r6 == vr.d) or (r9 ~= nil and math.abs(r9 - vr.at) < 0.45)
			else
				ok = r6 ~= nil and r6 == vr.d
			end
			local waited = elapsed - vr.at
			if ok then
				if G11.keyMode == nil then G11.keyMode = "keys" end
				table.remove(q, i)
			elseif (seqNow > (vr.seq or 0) and waited >= 0.16) or waited >= hard then
				G11.keyMode = "direct"
				table.remove(q, i)
				if vr.kind == "shift" then
					G11.fireShiftDirect(vr.dir, vr.base, now)
				elseif vr.kind == "push" then
					-- teclas não chegaram: recomeça os pushes no direto
					G11.presses = 0
					G11.shoveAt = -100
				elseif vr.kind == "slide" then
					pcall(function() G11.remote:FireServer(G11.token, "slide", nil, workspace:GetServerTimeNow()) end)
				else
					pcall(function() G11.remote:FireServer(G11.token, "jump", nil, workspace:GetServerTimeNow()) end)
				end
			else
				i = i + 1
			end
		end
	end

	function G11.autoRun(now)
		local r = G11.remote
		if not r or not r.Parent or G11.token == nil then return end
		if G11.duel or G11.ended then return end
		local objs = G11.objs
		if type(objs) ~= "table" or #objs == 0 then return end
		local gate = G11.gate or 9.8
		local speed = G11.speed or 24
		local elapsed = now - G11.startAt
		if elapsed < gate then return end
		local row = G11.rows and G11.rows[G11.slot] or nil
		if row and (row[4] or row[5] or row[16]) then return end
		local token = G11.token
		G11.checkVreq(now, elapsed, row)
		local dNow = G11.dist(now)
		if dNow >= 590 then return end

		-- mão agarrando (act 2): 3 pushes
		if row then
			local d0 = tonumber(row[2]) or 0
			local g13 = tonumber(row[13]) or 0
			local passed = (row[20] == true) or d0 > 259.01
			if g13 > 0 and G11.handDone and (elapsed - G11.handDone) >= 0.5 then passed = true end
			local gripped = g13 > 0 and not passed
			if gripped then
				if G11.gripKey ~= g13 then
					G11.gripKey = g13
					G11.gripSince = g13
					G11.presses = 0
					G11.handDone = nil
					G11.shoveAt = -100
					G11.vqPush = false
					G11.jumpAt = -100
					G11.lastJumpD, G11.lastSlideD = nil, nil
					G11.wish = nil
				end
				local ack = tonumber(row[15]) or 0
				if ack > 0 and not G11.handDone then G11.handDone = ack end
				if G11.keyMode ~= "direct" then
					-- tecla: o client controla presses/handDone; aperta W até o
					-- server confirmar (row[15] > 0 = handDone do server)
					if ack <= 0 and not G11.handDone and (elapsed - (G11.shoveAt or -100)) >= 0.1 then
						G11.shoveAt = elapsed
						if sendKey(KC_W) then
							if G11.keyMode == nil and not G11.vqPush then
								G11.vqPush = true
								G11.vq[#G11.vq + 1] = { kind = "push", p = 1, at = elapsed, seq = G11.tickSeq or 0, prev14 = tonumber(row[14]) or 0 }
							end
						end
					end
				elseif not G11.handDone and (elapsed - (G11.shoveAt or -100)) >= 0.09 then
					G11.shoveAt = elapsed
					local p = (G11.presses or 0) + 1
					if p > 3 then p = 3 end
					G11.presses = p
					pcall(function() r:FireServer(token, "push", p, workspace:GetServerTimeNow()) end)
					if p == 3 then
						local hd = (G11.gripSince or elapsed) + 0.134
						if hd < elapsed then hd = elapsed end
						G11.handDone = hd
					end
				end
				return
			elseif G11.gripKey ~= nil then
				G11.gripKey, G11.gripSince, G11.handDone, G11.presses, G11.shoveAt = nil, nil, nil, 0, -100
				G11.vqPush = false
			end
		end

		-- próximas linhas com vault (pulo / agachar)
		local jr, jd, sr, sd = nil, nil, nil, nil
		for i = 1, #objs do
			local o = objs[i]
			local d = tonumber(o.d) or 0
			if o.vault == "jump" then
				if d > dNow - 6 and (jd == nil or d < jd) then jr, jd = o, d end
			elseif o.vault == "slide" then
				if d - 0.8 > dNow - 1.5 and (sd == nil or d < sd) then sr, sd = o, d end
			end
		end

		-- pulo
		if jr then
			local gap = jd - dNow
			if G11.lastJumpD ~= jd and gap <= speed * 0.62 and gap >= -2.5 then
				if elapsed >= (G11.jumpAt or -100) + 0.575 + 0.01 then
					G11.lastJumpD = jd
					G11.jumpAt = elapsed
					if G11.keyMode ~= "direct" and sendKey(KC_SPACE) then
						if G11.keyMode == nil then
							G11.vq[#G11.vq + 1] = { kind = "jump", d = jd, at = elapsed, seq = G11.tickSeq or 0 }
						end
					else
						G11.keyMode = "direct"
						pcall(function() r:FireServer(token, "jump", nil, workspace:GetServerTimeNow()) end)
					end
				end
			end
		end

		-- agachar (não zera o jumpClock antes do gate de um pulo pendente;
		-- +3.1 cobre o lag do progresso local do client, ~1.44 studs, mais folga)
		if sr then
			local gap = sd - dNow
			local jumpPending = jr and jd < sd and (jd + 1.4 + 3.1) > dNow
			if not jumpPending then
				if G11.lastSlideD ~= sd and gap <= speed * 0.55 and gap >= 2.3
					and (elapsed - (G11.slideAt or -100)) >= 0.15 then
					G11.lastSlideD = sd
					G11.slideAt = elapsed
					if G11.keyMode ~= "direct" and (speed - 24) >= 1.99 and sendKey(KC_C) then
						if G11.keyMode == nil then
							G11.vq[#G11.vq + 1] = { kind = "slide", d = sd, at = elapsed, seq = G11.tickSeq or 0 }
						end
					else
						pcall(function() r:FireServer(token, "slide", nil, workspace:GetServerTimeNow()) end)
					end
				end
			end
		end

		-- troca de pista: linhas sem vault (lane/pit/lamp/dodge)
		local xNow = row and tonumber(row[1]) or nil
		if not xNow then xNow = G11.wish or 0 end
		if G11.wish == nil then
			local b = row and tonumber(row[7])
			if not b then b = math.floor(xNow / 9 + 0.5) * 9 end
			if b < -9 then b = -9 elseif b > 9 then b = 9 end
			G11.wish = b
		end
		local wish = G11.wish
		if (now - (G11.lastShiftAt or -100)) > 0.7 and math.abs(xNow - wish) > 4.6 then
			wish = math.floor(xNow / 9 + 0.5) * 9
			if wish < -9 then wish = -9 elseif wish > 9 then wish = 9 end
			G11.wish = wish
		end
		local dTick = row and tonumber(row[2]) or 0
		if dTick < 558 then
			local blocks = { [-9] = 1e9, [0] = 1e9, [9] = 1e9 }
			for i = 1, #objs do
				local o = objs[i]
				if not o.vault then
					local lx = ((tonumber(o.lane) or 2) - 2) * 9
					if blocks[lx] ~= nil then
						local g2 = (tonumber(o.d) or 0) - (o.pit and 4.4 or 7)
						if g2 + 5 > dNow and g2 < blocks[lx] then blocks[lx] = g2 end
					end
				end
			end
			local curBlock = blocks[wish] or 0
			local best, bestBlock = wish, curBlock
			for _, lx in ipairs({ -9, 0, 9 }) do
				if blocks[lx] > bestBlock + 0.5 then best, bestBlock = lx, blocks[lx] end
			end
			if best ~= wish then
				local dir = best > wish and 1 or -1
				local steps = math.abs(best - wish) / 9
				local gapT = 0.12
				local okPath = true
				for s = 1, steps - 1 do
					local midx = wish + dir * 9 * s
					if (blocks[midx] or 1e9) < dNow + speed * gapT * (s + 1) + 2 then
						okPath = false
						break
					end
				end
				if not okPath then
					-- sem caminho pro melhor: um passo pro lado com maior folga
					local l1, l2 = wish - 9, wish + 9
					local pick, pb = nil, curBlock + 0.5
					if blocks[l1] ~= nil and blocks[l1] > pb then pick, pb = l1, blocks[l1] end
					if blocks[l2] ~= nil and blocks[l2] > pb then pick, pb = l2, blocks[l2] end
					if pick then
						best = pick
						dir = best > wish and 1 or -1
						okPath = true
					end
				end
				if okPath and (now - (G11.lastShiftAt or -100)) >= gapT then
					G11.lastShiftAt = now
					local base = wish
					local w = base + dir * 9
					if w < -9 then w = -9 elseif w > 9 then w = 9 end
					G11.wish = w
					if G11.keyMode ~= "direct" and sendKey(dir > 0 and KC_D or KC_A) then
						if G11.keyMode == nil then
							G11.vq[#G11.vq + 1] = { kind = "shift", at = elapsed, seq = G11.tickSeq or 0, prevAck = row and tonumber(row[10]) or 0, dir = dir, base = base }
						end
					else
						G11.keyMode = "direct"
						G11.fireShiftDirect(dir, base, now)
					end
				end
			end
		end
	end

	function G11.tick()
		if not G11.remote or G11.remote.Parent == nil then
			if G11.conn then pcall(function() G11.conn:Disconnect() end) end
			G11.conn = nil
			G11.remote = nil
			pcall(G11.bind)
		end
		local now = workspace:GetServerTimeNow()
		pcall(G11.tickEsp, now)
		if G11.active and not G11.ended and not G11.duel
			and Config.G11Run and Config.G11Run.Enabled == true then
			pcall(G11.autoRun, now)
		end
	end

	function G11.shutdown()
		G11.dead = true
		G11.active = false
		if G11.conn then pcall(function() G11.conn:Disconnect() end) end
		G11.conn = nil
		pcall(G11.clearEsp)
	end

	_G.__NyxG11 = G11
	pcall(G11.bind)

	task.spawn(function()
		while not G11.dead do
			pcall(G11.tick)
			local busy = (G11.active and Config.G11Run and Config.G11Run.Enabled == true)
				or espWanted()
			task.wait(busy and 0.02 or 0.2)
		end
	end)
end)()

--══════════════════════════════════════════════════════════════════════
-- JOGO 12 (placeId 94217045453265): arena de luta
--   Ataque: ActionManager:TryQueueBasicAttack("Light"|"Heavy"|"Ultimate")
--     dispara Request.QueueBasicAttack(uniqueId, arma, ataque) e o server
--     confirma pelo mesmo evento. O ActionManager do jogo cuida do combo,
--     confirmacao e troca de ataque.
--   Defesa: quando um golpe vai te acertar o server manda
--     Update.RegisterImpact(impactId, dados) e o teu ActionManager resolve
--     no StepState seguinte (PreAnimation): IsParrying -> Parry,
--     IsBlocking -> Block, IsDodging -> Dodge, senao GetHit. O resultado
--     volta pelo Request.ResolveImpact. O auto dodge/block escuta esse
--     evento e liga os flags + manda StartDodge/StartBlock antes da
--     resolucao, entao o golpe cai como Dodge/Parry/Block.
--   Hitbox: no impacto o server manda Request.RequestHitboxOnImpact pro
--     cliente atacante e o cliente responde com (Root.CFrame, os.clock(),
--     token). O server usa esse CFrame com o hitboxCFrame/hitboxSize do
--     AttackInfo. O expander troca o CFrame por um posicionado no alvo
--     (o token do server e mantido), entao o hitbox cai em cima dele
--     em qualquer distancia/angulo.
--   Auto-face: SetDesiredLookDirection reescrito pro alvo escolhido.
--══════════════════════════════════════════════════════════════════════
;(function()
	if not NYX_IS_G12 then return end

	local G12 = {
		dead = false,
		rem = {},
		conns = {},
		bound = false,
		ctrl = nil,
		handler = nil,
		target = nil,
		targets = {},
		hitCf = nil,
		hitCfById = {},
		lookVec = nil,
		cnt = { Dodge = 0, Parry = 0, Block = 0, GetHit = 0 },
		lastRes = nil,
		nAtk = 0,
		nUlt = 0,
		lastAtk = -10,
		lastEquip = -10,
		blockHeld = false,
		blockUntil = 0,
		blockPrevB = nil,
		blockPrevP = nil,
		dodgeHeld = false,
		dodgeUntil = 0,
		dodgePrev = nil,
		wrappedAM = nil,
		wrappedOrig = nil,
		jumpCa = nil,
		jumpCaPrev = nil,
		status = "",
	}
	_G.__NyxG12 = G12

	local function refreshRemotes()
		local r = ReplicatedStorage:FindFirstChild("Remotes")
		local pc = r and r:FindFirstChild("PlayerCharacter")
		local req = pc and pc:FindFirstChild("Request")
		local upd = pc and pc:FindFirstChild("Update")
		if not (req and upd) then return end
		G12.rem.hitbox       = req:FindFirstChild("RequestHitboxOnImpact")
		G12.rem.look         = req:FindFirstChild("SetDesiredLookDirection")
		G12.rem.resolve      = req:FindFirstChild("ResolveImpact")
		G12.rem.startBlock   = req:FindFirstChild("StartBlock")
		G12.rem.releaseBlock = req:FindFirstChild("ReleaseBlock")
		G12.rem.startDodge   = req:FindFirstChild("StartDodge")
		G12.rem.equip        = req:FindFirstChild("SetEquippedWeapon")
		G12.rem.crit         = req:FindFirstChild("CriticalStrike")
		G12.rem.hold         = req:FindFirstChild("HoldBasicAttack")
		G12.rem.impact       = upd:FindFirstChild("RegisterImpact")
	end

	local function getHandler()
		local h = G12.handler
		if h then
			local ok, root = pcall(function() return h.Root end)
			if ok and root and root.Parent then return h end
		end
		local ok, ctrl = pcall(require, ReplicatedStorage.Controllers.CharacterController)
		if not ok or type(ctrl) ~= "table" then return nil end
		G12.ctrl = ctrl
		local ok2, hh = pcall(function() return ctrl:GetLocalCharacterHandler() end)
		if ok2 and type(hh) == "table" then
			G12.handler = hh
			return hh
		end
		return nil
	end

	local function myRootPart(h)
		local ok, r = pcall(function() return h and h.Root end)
		if ok and r and r.Parent then return r end
		local ch = LocalPlayer.Character
		if ch then return ch:FindFirstChild("HumanoidRootPart") end
		return nil
	end

	-- Auto attack sem travar o personagem: o ActionManager do jogo cancela
	-- o ataque quando DesiredMoveDirection > 0 e o BasicAttack zera o
	-- WalkSpeed (MovementProperties Static). Envolvemos o StepState do
	-- ActionManager na instancia local: durante o StepState a direcao fica
	-- zerada (nao cancela o ataque) e depois volta pro PhysicsComponent
	-- andar; o MovementProperties do BasicAttack e limpo pra usar o
	-- movimento default (andar/pular/strafe). So vale com o auto attack ON.
	local function wrapAM(h)
		local am = h and h.ActionManager
		if not am or G12.wrappedAM == am then return end
		local orig = am.StepState
		if type(orig) ~= "function" then return end
		G12.wrappedAM = am
		G12.wrappedOrig = orig
		local function step(self, ...)
			local hh = self.CharacterHandler
			local cfg = Config.G12Attack or {}
			local free = cfg.Enabled == true and cfg.FreeMove ~= false
			local saved = nil
			if free and hh then
				saved = hh.DesiredMoveDirection
				hh.DesiredMoveDirection = Vector3.new(0, 0, 0)
			end
			local ok, ret = pcall(orig, self, ...)
			if free and hh then
				hh.DesiredMoveDirection = saved
				local ca = self.CurrentAction
				if ca and ca.ActionType == "BasicAttack" then
					ca.MovementProperties = nil
				end
			end
			if not ok then error(ret) end
			return ret
		end
		am.StepState = step
	end

	local function collectTargets(h, myPos, range)
		local list = {}
		local seen = {}
		local localModels = {}
		if h then
			if h.OriginalModel ~= nil then localModels[h.OriginalModel] = true end
			if h.Model ~= nil then localModels[h.Model] = true end
		end
		if LocalPlayer.Character ~= nil then localModels[LocalPlayer.Character] = true end

		local blocked = {}
		for _, n in ipairs({ "TopPlayerStatues", "LobbyMap", "EmptySpawnerMap", "ClanStages" }) do
			local f = Workspace:FindFirstChild(n)
			if f then blocked[#blocked + 1] = f end
		end
		local function isBlocked(m)
			for i = 1, #blocked do
				if m == blocked[i] or m:IsDescendantOf(blocked[i]) then return true end
			end
			return false
		end

		local function consider(m)
			if m == nil or seen[m] then return end
			if localModels[m] then return end
			if not m:IsA("Model") or m.Parent == nil then return end
			if m.Name == "Player_Client" or m.Name == "RemoteCollider" or m.Name == "RootCollider" then return end
			if isBlocked(m) then return end
			local uid = m:GetAttribute("UserId")
			if uid ~= nil then
				if tonumber(uid) == LocalPlayer.UserId then return end
				local pl = Players:GetPlayerByUserId(tonumber(uid))
				if pl and LocalPlayer.Team ~= nil and pl.Team == LocalPlayer.Team then return end
			end
			local hum = m:FindFirstChildOfClass("Humanoid")
			if not hum or hum.Health <= 0 then return end
			if m:GetAttribute("IsUntargetable") == true then return end
			local hp = m:GetAttribute("Health")
			if type(hp) == "number" and hp <= 0 then return end
			local root = m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart
			if not root then return end
			local p = root.Position
			local dx = p.X - myPos.X
			local dy = p.Y - myPos.Y
			local dz = p.Z - myPos.Z
			local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
			if dist > range then return end
			seen[m] = true
			local ids = {}
			local ucid = m:GetAttribute("UniqueCharacterId")
			if ucid ~= nil then ids[#ids + 1] = tostring(ucid) end
			ids[#ids + 1] = tostring(m.Name)
			list[#list + 1] = { model = m, root = root, pos = p, dist = dist, hum = hum, ids = ids }
		end

		local okT, tagged = pcall(function()
			return game:GetService("CollectionService"):GetTagged("CustomCharacter")
		end)
		if okT and type(tagged) == "table" then
			for i = 1, #tagged do consider(tagged[i]) end
		end
		for _, pl in ipairs(Players:GetPlayers()) do
			if pl ~= LocalPlayer and pl.Character then consider(pl.Character) end
		end
		for _, ch in ipairs(Workspace:GetChildren()) do
			if ch:IsA("Model") then
				consider(ch)
			elseif ch:IsA("Folder") and not isBlocked(ch) then
				for _, sub in ipairs(ch:GetChildren()) do
					if sub:IsA("Model") then
						consider(sub)
					elseif sub:IsA("Folder") then
						for _, s2 in ipairs(sub:GetChildren()) do
							if s2:IsA("Model") then consider(s2) end
						end
					end
				end
			end
		end
		table.sort(list, function(a, b) return a.dist < b.dist end)
		return list
	end

	local function currentHitboxCFrame(h)
		local am = h and h.ActionManager
		local ca = am and am.CurrentAction
		local ai = ca and ca.AttackInfo
		if type(ai) == "table" and type(ai.impacts) == "table" then
			for i = 1, #ai.impacts do
				local ii = ai.impacts[i] and ai.impacts[i].impactInfo
				if ii and typeof(ii.hitboxCFrame) == "CFrame" then
					return ii.hitboxCFrame
				end
			end
		end
		return CFrame.new(0, 0, -3.5)
	end

	local function getTLC()
		if G12.tlc then return G12.tlc end
		local ok, gm = pcall(require, ReplicatedStorage.GameManager)
		if not ok or type(gm) ~= "table" then return nil end
		local ok2, c = pcall(function() return gm:GetController("TargetLockController") end)
		if ok2 and type(c) == "table" then
			G12.tlc = c
			return c
		end
		return nil
	end
	function G12.tryBranch(h, am, cfgA)
		if cfgA.Branch == false or not G12.rem.hold then return end
		local qp = am._queuedActionProperties
		if type(qp) ~= "table" or qp.uniqueId == nil then return end
		local okW, wh = pcall(function() return h:GetEquippedWeaponHandler() end)
		local wi = okW and wh and wh.WeaponInfo
		local ai = wi and wi.BasicAttackTypes and wi.BasicAttackTypes[qp.attackName]
		local br = ai and ai.branch
		local ht = br and tonumber(br.holdTime)
		if not ht or ht <= 0 then return end
		local uid = qp.uniqueId
		task.delay(ht, function()
			if G12.dead then return end
			if G12.rem.hold then pcall(function() G12.rem.hold:FireServer(uid) end) end
		end)
	end
	local function releaseBlock(h, now)
		if not G12.blockHeld or now < G12.blockUntil then return end
		G12.blockHeld = false
		if h then
			pcall(function()
				h.IsBlocking = G12.blockPrevB
				h.IsParrying = G12.blockPrevP
			end)
		end
		if G12.rem.releaseBlock then
			pcall(function() G12.rem.releaseBlock:FireServer() end)
		end
	end

	local function forceBlock(h, now)
		local win = math.clamp(tonumber(Config.G12Block.Window) or 0.4, 0.1, 1.5)
		if not G12.blockHeld then
			G12.blockPrevB = h.IsBlocking
			G12.blockPrevP = h.IsParrying
			G12.blockHeld = true
			if G12.rem.startBlock then
				pcall(function()
					G12.rem.startBlock:FireServer({ startTime = now, blockStrength = 1 })
				end)
			end
		end
		h.IsBlocking = true
		h.IsParrying = (Config.G12Block.Parry ~= false)
		G12.blockUntil = now + win
	end

	local function forceDodge(h, now, data)
		local win = math.clamp(tonumber(Config.G12Dodge.Window) or 0.35, 0.1, 1.5)
		if not G12.dodgeHeld then
			G12.dodgePrev = h.IsDodging
			G12.dodgeHeld = true
			local dir = Vector3.new(1, 0, 0)
			local root = myRootPart(h)
			local att = data and data.attackerCharacter
			if att and root then
				local ar = att:FindFirstChild("HumanoidRootPart")
				if ar then
					local dx = root.Position.X - ar.Position.X
					local dz = root.Position.Z - ar.Position.Z
					local mag = math.sqrt(dx * dx + dz * dz)
					if mag > 0.05 then dir = Vector3.new(dx / mag, 0, dz / mag) end
				end
			elseif data and typeof(data.attackDirection) == "Vector3" then
				local ad = data.attackDirection
				dir = Vector3.new(-ad.Z, 0, ad.X)
				if dir.Magnitude > 0.01 then
					dir = dir.Unit
				else
					dir = Vector3.new(1, 0, 0)
				end
			end
			local aid = tostring(500 + (math.floor(now * 100) % 400))
			local am = h.ActionManager
			if am and type(am._newActionId) == "function" then
				local ok, id = pcall(function() return am:_newActionId() end)
				if ok and id ~= nil then aid = id end
			end
			if G12.rem.startDodge then
				pcall(function()
					G12.rem.startDodge:FireServer({
						startTime = now,
						actionId = aid,
						direction = dir,
						isReverse = false,
						dodgeStamina = 1,
					})
				end)
			end
		end
		h.IsDodging = true
		G12.dodgeUntil = now + win
	end

	local function onImpact(_, data)
		local h = getHandler()
		if not h or G12.dead then return end
		local now = os.clock()
		if Config.G12Block and Config.G12Block.Enabled == true then
			forceBlock(h, now)
		end
		if Config.G12Dodge and Config.G12Dodge.Enabled == true then
			forceDodge(h, now, data)
		end
	end

	function G12.ensure()
		if G12.dead then return end
		refreshRemotes()
		if not G12.bound and G12.rem.impact ~= nil then
			G12.bound = true
			local c = G12.rem.impact.OnClientEvent:Connect(function(impactId, data)
				pcall(onImpact, impactId, data)
			end)
			G12.conns[#G12.conns + 1] = c
		end
		pcall(getHandler)
	end

	function G12.shutdown()
		G12.dead = true
		for i = 1, #G12.conns do
			pcall(function() G12.conns[i]:Disconnect() end)
		end
		G12.conns = {}
		if G12.jumpCa then
			pcall(function() G12.jumpCa.CanCancel = G12.jumpCaPrev end)
		end
		G12.jumpCa = nil
		if G12.wrappedAM and G12.wrappedOrig then
			pcall(function() G12.wrappedAM.StepState = G12.wrappedOrig end)
		end
		G12.wrappedAM = nil
		G12.wrappedOrig = nil
		local h = G12.handler
		if h then
			if G12.blockHeld then
				pcall(function()
					h.IsBlocking = G12.blockPrevB
					h.IsParrying = G12.blockPrevP
				end)
				if G12.rem.releaseBlock then
					pcall(function() G12.rem.releaseBlock:FireServer() end)
				end
			end
			if G12.dodgeHeld then
				pcall(function() h.IsDodging = G12.dodgePrev end)
			end
		end
		G12.blockHeld = false
		G12.dodgeHeld = false
		G12.hitCf = nil
		G12.lookVec = nil
		G12.hitCfById = {}
	end

	task.spawn(function()
		while not G12.dead do
			local ok, err = pcall(function()
				G12.ensure()
				local now = os.clock()
				local h = getHandler()

				if h then
					pcall(wrapAM, h)
					releaseBlock(h, now)
					if G12.dodgeHeld and now >= G12.dodgeUntil then
						G12.dodgeHeld = false
						pcall(function() h.IsDodging = G12.dodgePrev end)
					end
				end

				local cfgA = Config.G12Attack or {}
				local cfgH = Config.G12Hit or {}
				local atkRange = math.clamp(tonumber(cfgA.Range) or 60, 5, 500)
				local hitRange = math.clamp(tonumber(cfgH.Range) or 80, 5, 500)

				G12.target = nil
				G12.lookVec = nil
				G12.hitCf = nil
				G12.hitCfById = {}

				local root = h and myRootPart(h)
				local myPos = root and root.Position
				local atkTarget, hbTarget = nil, nil

				if h and myPos then
					local list = collectTargets(h, myPos, 10000)
					G12.targets = list
					for _, ent in ipairs(list) do
						if atkTarget == nil and ent.dist <= atkRange then atkTarget = ent end
						if hbTarget == nil and ent.dist <= hitRange then hbTarget = ent end
					end

					if cfgH.Enabled == true then
						local hc = currentHitboxCFrame(h)
						local inv = hc:Inverse()
						for _, ent in ipairs(list) do
							local cf = CFrame.new(ent.pos) * inv
							ent.cf = cf
							for i = 1, #ent.ids do
								G12.hitCfById[ent.ids[i]] = cf
							end
						end
						local pick = atkTarget or hbTarget
						G12.hitCf = pick and pick.cf or nil
					end

					local aimT = atkTarget or hbTarget
					if aimT and cfgA.Face ~= false then
						local dx = aimT.pos.X - myPos.X
						local dz = aimT.pos.Z - myPos.Z
						local mag = math.sqrt(dx * dx + dz * dz)
						if mag > 0.01 then
							G12.lookVec = Vector3.new(dx / mag, 0, dz / mag)
							if h.DesiredLookDirection ~= nil then
								h.DesiredLookDirection = G12.lookVec
								h.DesiredLookResponsiveness = 80
							end
						end
					end

					if cfgA.Enabled == true and atkTarget then
						G12.target = atkTarget
						local am = h.ActionManager
						local ca = am and am.CurrentAction
						local jumpWant = (h._desiredQueuedAction == "Jump") or (am and am._queuedActionType == "Jump")
						if jumpWant then
							if ca and ca.ActionType == "BasicAttack" then
								if G12.jumpCa ~= ca then
									G12.jumpCa = ca
									G12.jumpCaPrev = ca.CanCancel
								end
								ca.CanCancel = true
							end
						elseif G12.jumpCa then
							if ca == G12.jumpCa then
								pcall(function() G12.jumpCa.CanCancel = G12.jumpCaPrev end)
							end
							G12.jumpCa = nil
						end
						if not jumpWant then
							if not h.EquippedWeapon then
								if now - G12.lastEquip >= 1 then
									G12.lastEquip = now
									if G12.rem.equip then
										pcall(function() G12.rem.equip:FireServer(true) end)
									end
								end
							else
								local am = h.ActionManager
								if am and type(am.TryQueueBasicAttack) == "function" then
									local didUlt = false
									if cfgA.Crit ~= false then
										local tlc = getTLC()
										local ct = tlc and tlc.CriticalStrikeTarget
										if ct and G12.rem.crit then
											pcall(function() G12.rem.crit:FireServer(ct.Parent) end)
											G12.nCrit = (G12.nCrit or 0) + 1
											didUlt = true
										end
									end
									if cfgA.Ultimate ~= false then
										local om = h.OriginalModel
										local energy = om and om:GetAttribute("UltimateEnergy") or 0
										if energy >= 100 then
											local okU, qU = pcall(am.TryQueueBasicAttack, am, "Ultimate")
											if okU and qU then
												didUlt = true
												G12.nUlt = G12.nUlt + 1
											end
										end
									end
									if not didUlt then
										local mode = cfgA.Mode
										if mode ~= "Heavy" and mode ~= "Light" then mode = "Light" end
										local okQ, q = pcall(am.TryQueueBasicAttack, am, mode)
										if okQ and q then
											G12.nAtk = G12.nAtk + 1
											G12.lastAtk = now
											pcall(G12.tryBranch, h, am, cfgA)
										end
									end
								end
							end
						end
					end
				else
					G12.targets = {}
				end
			end)
			if not ok then
				G12.status = "erro: " .. tostring(err)
			else
				G12.status = ""
			end
			task.wait(0.04)
		end
	end)
end)()

--══════════════════════════════════════════════════════════════════════
-- JOGO 13 (placeId 79977242861563): FootballShot — futebol 1v1 (penalti)
--   Chute: RequestShot({MatchId, AttemptId, samples={...}, target=V3}).
--     samples = swipe {time, position=Vector2} normalizado pela menor
--     dimensao da tela; o server roda ShotMath.Analyze(samples) (power,
--     curveInput, techniqueError, releaseDirection) e ShotMath.BuildShot
--     (trajetoria, duracao, curva = curveInput * StyleCurve). target = ponto
--     no plano do gol (Z = Geometry.GoalZ). O auto chute monta um swipe
--     sintetico (60Hz, arco lateral) que passa no Analyze com forca cheia
--     e curveInput = +-1, mira no canto mais longe do goleiro e curva pro
--     lado contrario (a bola sai pro lado do goleiro e volta pro canto).
--     O AimOffset do server (StyleMath.AimOffset) e medido pelo
--     ShotState.Shot.target e compensado no chute seguinte.
--   Defesa: RequestDive({MatchId, AttemptId, Drag=Vector2, ReleasedAt=now}).
--     Drag = puxao normalizado (mag 0.6 = forca total); +X na tela do
--     goleiro = -X do mundo (goleiro olha pro atacante em +Z). O server
--     converte com KeeperPullMath.Gesture -> KeeperMath.Gesture (Direction
--     normalizada por Chebyshev, Reach/Height escalados pelo Power).
--     O auto defesa le o Shot do ShotState, calcula o ponto onde a bola
--     cruza o plano do goleiro (Z = KeeperCenter.Z + 1.25*scale), escolhe
--     o Power/Direction que poe o alvo da dive exatamente nesse ponto e
--     manda o Drag no instante certo (cross - Travel) pra pose chegar
--     junto com a bola.
--   ESP: desenha ShotMath.Position(shot, s) (s=0..1) e os marcadores do
--     alvo (plano do gol) e do cruzamento no plano do goleiro.
--   Sem aim/ESP generico do hub (onFrame retorna cedo pro G13).
--══════════════════════════════════════════════════════════════════════
;(function()
	if not NYX_IS_G13 then return end

	local G13 = {
		dead = false,
		conns = {},
		state = nil,
		stateAt = 0,
		-- auto chute
		shotAttempt = nil,
		shotTryAttempt = nil,
		shotTries = 0,
		shotSentAt = -10,
		shotSentTarget = nil,
		shotCal = nil,
		aimErr = Vector3.new(0, 0, 0),
		alt = false,
		readyAttempt = nil,
		readyAt = 0,
		-- auto defesa
		diveKey = nil,
		diveAttempt = nil,
		saveCounted = nil,
		diveSentAt = -10,
		divePlan = nil,
		-- status
		note = "",
		nShots = 0,
		nDives = 0,
		nSaves = 0,
		-- esp
		traj = nil,
	}
	_G.__NyxG13 = G13

	-- ── constantes (Tuning/MatchTuning do jogo com fallback) ──
	local TUNE = {
		BallRadius = 1,
		GoalWidth = 31.9,
		GoalHeight = 10.633333333333333,
		GoalDistance = 54.09836065573771,
		MaxBallSpeed = 97.5,
		MinBallSpeed = 41.25,
		SlowStrokeSpeed = 0.35,
		FastStrokeSpeed = 2.4,
		MaxCurve = 9.5,
		CurveInputForMax = 0.14,
		CurveDeadzone = 0.006,
		MinStrokeLength = 0.08,
		MinStrokeChord = 0.055,
		MinStrokeDuration = 0.04,
		MaxStrokeDuration = 3.2,
		MaxSamples = 256,
	}
	local MT = {
		DiveThreshold = 0.02,
		DiveReach = 17.5,
		DiveHeight = 9,
		DiveFullDragLength = 0.225,
		DiveSpeedMin = 0.3,
		DiveSpeedMax = 2,
		DiveMinReachScale = 0.15,
		DiveMaxDrag = 8,
		LowDiveUpwardTolerance = 0.15,
		DiveNearBodyFraction = 0.4,
		DiveFarBodyFraction = 1.05,
		DiveStrokePaceLow = 0.8,
		DiveStrokePaceHigh = 1.15,
		DiveTravelMin = 0.1568627450980392,
		DiveTravelMax = 1.1764705882352942,
		DiveFallTime = 0.32,
		DiveRecovery = 0.6,
		DiveGroundPause = 0.18,
		DiveRepeatDelay = 0.15,
		GloveContactHold = 0.14,
		KeeperCloseContactHold = 0.22,
		GloveContactStart = 0.35,
		KeeperLeadReachTime = 0.08,
		KeeperLowHeight = 1.6,
		KeeperLowDiveHeight = 1.2,
		DiveNearLowDrop = 0.65,
		KeeperCloseLowDrop = 1.05,
		HumanDiveSideAllowance = 2,
		HumanDiveTopAllowance = 1,
		HumanDiveRangeMultiplier = 1.15,
		KeeperCenterHeight = 3,
	}

	local function grab(dst, src, keys)
		if type(src) ~= "table" then return end
		for i = 1, #keys do
			local k = keys[i]
			local v = src[k]
			if type(v) == "number" then dst[k] = v end
		end
	end

	-- ── remotes ──
	local RS = game:GetService("ReplicatedStorage")
	local folder = RS:WaitForChild("FootballShot", 20)
	if not folder then return end
	local remShot = folder:WaitForChild("RequestShot", 15)
	local remDive = folder:WaitForChild("RequestDive", 15)
	local remState = folder:WaitForChild("ShotState", 15)
	local remGet = folder:WaitForChild("GetState", 15)
	if not (remShot and remDive and remState and remGet) then return end

	-- ── modulos do jogo (so pra puxar as constantes atuais) ──
	do
		local okT, tt = pcall(function()
			local m = folder:FindFirstChild("Tuning")
			if m then return require(m) end
		end)
		if okT then
			grab(TUNE, tt, {
				"BallRadius", "GoalWidth", "GoalHeight", "GoalDistance",
				"MaxBallSpeed", "MinBallSpeed", "SlowStrokeSpeed", "FastStrokeSpeed",
				"MaxCurve", "CurveInputForMax", "CurveDeadzone", "MinStrokeLength",
				"MinStrokeChord", "MinStrokeDuration", "MaxStrokeDuration", "MaxSamples",
			})
		end
		local okM, mt = pcall(function()
			local m = folder:FindFirstChild("MatchTuning")
			if m then return require(m) end
		end)
		if okM then
			grab(MT, mt, {
				"DiveThreshold", "DiveReach", "DiveHeight", "DiveFullDragLength",
				"DiveSpeedMin", "DiveSpeedMax", "DiveMinReachScale", "DiveMaxDrag",
				"LowDiveUpwardTolerance", "DiveNearBodyFraction", "DiveFarBodyFraction",
				"DiveStrokePaceLow", "DiveStrokePaceHigh", "DiveTravelMin", "DiveTravelMax",
				"DiveFallTime", "DiveRecovery", "DiveGroundPause", "DiveRepeatDelay",
				"GloveContactHold", "KeeperCloseContactHold", "GloveContactStart",
				"KeeperLeadReachTime", "KeeperLowHeight", "KeeperLowDiveHeight",
				"DiveNearLowDrop", "KeeperCloseLowDrop", "HumanDiveSideAllowance",
				"HumanDiveTopAllowance", "HumanDiveRangeMultiplier", "KeeperCenterHeight",
			})
		end
	end

	--───────────────────────── SHOTMATH (fallback) ─────────────────────
	-- replica exata do ShotMath.Analyze do jogo (usado pra validar os
	-- samples sinteticos antes de mandar e achar o comprimento do arco).
	local function ownAnalyze(samples)
		if type(samples) ~= "table" or #samples < 2 or #samples > TUNE.MaxSamples then return nil end
		local last = -1
		for i = 1, #samples do
			local sp = samples[i]
			if type(sp) ~= "table" then return nil end
			local p = sp.position
			if typeof(p) ~= "Vector2" then return nil end
			if math.abs(p.X) > 10 or math.abs(p.Y) > 10 then return nil end
			local t = sp.time
			if type(t) ~= "number" or t < 0 or t < last or t > TUNE.MaxStrokeDuration then return nil end
			last = t
		end
		if samples[1].time ~= 0 then return nil end
		local dur = samples[#samples].time
		if dur < TUNE.MinStrokeDuration or dur > TUNE.MaxStrokeDuration then return nil end
		local pts = { samples[1].position }
		local active, total = 0, 0
		for i = 2, #samples do
			local d = samples[i].position - samples[i - 1].position
			if d.Magnitude > 0.00001 then
				local dt = samples[i].time - samples[i - 1].time
				if dt <= 0 then return nil end
				active = active + dt
				total = total + d.Magnitude
				pts[#pts + 1] = samples[i].position
			end
		end
		local sm = {}
		local curv, curvW, rev = 0, 0, 0
		for i = 1, #pts do
			local p = pts[i]
			sm[i] = p
			if i > 1 and i < #pts then
				local a = p - pts[i - 1]
				local b = pts[i + 1] - p
				local c = pts[i + 1] - pts[i - 1]
				if c.Magnitude > 0.00001 then
					local perp = Vector2.new(-c.Y, c.X).Unit
					local w = math.min(a.Magnitude, b.Magnitude)
					curv = curv + a:Dot(perp) ^ 2 * w
					curvW = curvW + w
				end
				if a.Magnitude > 0.00001 and b.Magnitude > 0.00001 and a.Unit:Dot(b.Unit) < -0.35 then
					rev = rev + math.min(a.Magnitude, b.Magnitude)
				end
				sm[i] = (pts[i - 1] + p * 2 + pts[i + 1]) / 4
			end
		end
		local p0 = sm[1]
		local chord = sm[#sm] - p0
		if chord.Magnitude < TUNE.MinStrokeChord then return nil end
		local perp = Vector2.new(-chord.Y, chord.X).Unit
		if perp.X < 0 then perp = -perp end
		local len, lat = 0, 0
		for i = 2, #sm do
			local a, b = sm[i - 1], sm[i]
			local d = (b - a).Magnitude
			len = len + d
			lat = lat + ((a + b) * 0.5 - p0):Dot(perp) * d
		end
		if len < TUNE.MinStrokeLength then return nil end
		local v44 = lat / len
		local sgn = 0
		if v44 > 0 then sgn = 1 elseif v44 < 0 then sgn = -1 end
		local curveInput = sgn * math.clamp((math.abs(v44) - TUNE.CurveDeadzone) / TUNE.CurveInputForMax, 0, 1)
		local spd = (len / math.max(active, TUNE.MinStrokeDuration) - TUNE.SlowStrokeSpeed) / (TUNE.FastStrokeSpeed - TUNE.SlowStrokeSpeed)
		local power = math.clamp(spd, 0, 1)
		local rel = Vector2.new(0, 0)
		local left = 0.05
		for i = #sm, 2, -1 do
			local d = sm[i] - sm[i - 1]
			if d.Magnitude > 0.00001 then
				local take = math.min(left, d.Magnitude)
				rel = rel + d.Unit * take
				left = left - take
				if left <= 0.00001 then break end
			end
		end
		local v57 = curv / math.max(curvW, 0.00001)
		local t58 = (math.sqrt(v57) - 0.003) / 0.012
		local t59 = (rev / math.max(total, 0.00001) - 0.05) / 0.25
		local tech = math.clamp(math.max(t58, t59), 0, 1)
		return {
			speed = TUNE.MinBallSpeed + (TUNE.MaxBallSpeed - TUNE.MinBallSpeed) * power,
			curve = curveInput * TUNE.MaxCurve,
			curveInput = curveInput,
			power = power,
			displacement = chord,
			releaseDirection = rel.Magnitude > 0.00001 and rel.Unit or chord.Unit,
			techniqueError = tech,
			activeDuration = active,
			len = len,
		}
	end

	-- swipe sintetico: corda reta pra cima (0,-C) + arco lateral A*4u(1-u)
	-- 60Hz; A=0.281 -> curveInput ~1.0; T vem do comprimento/speed da forca.
	local function makeSamples(power, curveK, sign)
		power = math.clamp(tonumber(power) or 1, 0.05, 1)
		curveK = math.clamp(tonumber(curveK) or 0, 0, 1)
		if type(sign) ~= "number" or sign == 0 then sign = 1 end
		if sign < 0 then sign = -1 end
		local C = 0.30
		local A = 0.281 * curveK
		local function build(T, n)
			local out = {}
			for i = 0, n - 1 do
				local u = i / (n - 1)
				local x = A * 4 * u * (1 - u)
				if sign < 0 then x = -x end
				out[#out + 1] = { time = T * u, position = Vector2.new(x, -C * u) }
			end
			return out
		end
		local probe = ownAnalyze(build(0.20, 13))
		local len = (probe and probe.len) or 0.635
		local speed = TUNE.SlowStrokeSpeed + (TUNE.FastStrokeSpeed - TUNE.SlowStrokeSpeed) * power
		local T = len / math.max(speed, 0.05)
		T = math.clamp(T, TUNE.MinStrokeDuration + 0.01, TUNE.MaxStrokeDuration - 0.01)
		local n = math.clamp(math.floor(T * 60 + 0.5) + 1, 2, 48)
		local s = build(T, n)
		local an = ownAnalyze(s)
		if not an then return nil end
		return s, an
	end

	-- ShotMath.Position (v1 lerp+bow, v2/v3 balistico + knuckle, v4 banana)
	local function knuckleMotion(shot, s)
		local k = shot.knuckle
		if type(k) ~= "table" or s <= k.StartFraction or s >= 1 then return Vector3.new(0, 0, 0) end
		local u = (s - k.StartFraction) / (1 - k.StartFraction)
		local pi = math.pi
		local t171 = math.sin(pi * u) ^ 2
		local t173 = pi * math.sin(2 * pi * u)
		local t174 = 2 * pi * k.Cycles
		local t175 = t174 * u + k.Phase
		local t176 = math.sin(t175)
		local t178 = math.sin(t175 + 1.7)
		local axis = shot.curveAxis or Vector3.new(1, 0, 0)
		return axis * (t171 * t176 * k.SideAmplitude) + Vector3.new(0, 1, 0) * (t171 * t178 * k.UpAmplitude)
	end

	local function ownShotPos(shot, s)
		local ver = shot.trajectoryVersion
		if ver == 2 or ver == 3 then
			local t = s * shot.duration
			return shot.origin + shot.launchVelocity * t + shot.acceleration * (0.5 * t * t) + knuckleMotion(shot, s)
		elseif ver == 4 then
			local t = s * shot.duration
			local axis = shot.curveAxis or Vector3.new(1, 0, 0)
			return shot.origin + shot.launchVelocity * t + shot.acceleration * (0.5 * t * t) - axis * (2.116534735957599 * shot.curve * s ^ 4)
		end
		local axis = shot.curveAxis or Vector3.new(1, 0, 0)
		local bow = axis * shot.curve + Vector3.new(0, 1, 0) * shot.arc
		return shot.origin:Lerp(shot.target, s) + bow * (4 * s * (1 - s))
	end

	--───────────────────────── KEEPERMATH (fallback) ───────────────────
	local function keeperBounds(geo)
		local gc = geo.GoalCenter
		local gcX = 400
		if typeof(gc) == "Vector3" then gcX = gc.X end
		local gw = tonumber(geo.GoalWidth) or TUNE.GoalWidth
		local gh = tonumber(geo.GoalHeight) or TUNE.GoalHeight
		local fy = tonumber(geo.FloorY) or 0.35
		local gl = tonumber(geo.GoalLeft) or (gcX - gw * 0.5)
		local gr = tonumber(geo.GoalRight) or (gcX + gw * 0.5)
		local gt = tonumber(geo.GoalTop) or (fy + gh)
		local sa = tonumber(geo.KeeperDiveSideAllowance) or MT.HumanDiveSideAllowance
		local ta = tonumber(geo.KeeperDiveTopAllowance) or MT.HumanDiveTopAllowance
		return gl - sa, gr + sa, gt + ta
	end

	local function keeperCenter(geo, st)
		if type(geo) == "table" and typeof(geo.KeeperCenter) == "Vector3" then return geo.KeeperCenter end
		if type(st) == "table" and typeof(st.KeeperCenter) == "Vector3" then return st.KeeperCenter end
		local gc = type(geo) == "table" and geo.GoalCenter or nil
		local fy = tonumber(geo and geo.FloorY) or 0.35
		local scale = tonumber(geo and geo.KeeperSizeScale) or 1
		local x = 400
		local z = (tonumber(geo and geo.GoalZ) or 10) + 5
		if typeof(gc) == "Vector3" then x = gc.X end
		return Vector3.new(x, fy + MT.KeeperCenterHeight * scale, z)
	end

	local function keeperFloorHeight(geo, dive, motion)
		local scale = tonumber(geo.KeeperSizeScale) or 1
		local fy = tonumber(geo.FloorY) or 0.35
		local kc = keeperCenter(geo, nil)
		local base = fy + (dive.LowDive and MT.KeeperLowDiveHeight or MT.KeeperLowHeight) * scale
		local close = tonumber(dive.CloseSave) or 0
		local drop = MT.DiveNearLowDrop + (MT.KeeperCloseLowDrop - MT.DiveNearLowDrop) * close
		if not dive.LowDive then
			return kc.Y + (base - kc.Y) * motion.Extension
		end
		local v88 = kc.Y - drop * scale
		local v89 = math.max(base, v88)
		return v89 + (base - v89) * motion.Extension
	end

	local function keeperSelectMotion(geo, dive)
		local origin = dive.Origin or keeperCenter(geo, nil)
		local bL, bR, bTop = keeperBounds(geo)
		local v41 = origin.X - dive.Direction.X * (dive.Reach or MT.DiveReach)
		local lateral = math.abs(math.clamp(v41, bL, bR) - origin.X)
		local bodyH = tonumber(geo.KeeperBodyHeight) or 5.8
		local frac = lateral / math.max(bodyH, 0.1)
		local ext = math.clamp((frac - MT.DiveNearBodyFraction) / (MT.DiveFarBodyFraction - MT.DiveNearBodyFraction), 0, 1)
		ext = ext * ext * (3 - 2 * ext)
		local up = math.max(0, math.min(dive.Direction.Y * (dive.Height or MT.DiveHeight), bTop - origin.Y))
		return { Extension = ext, Upward = up, Lateral = lateral, frac = frac }
	end

	local function keeperTarget(geo, dive, motion)
		local origin = dive.Origin or keeperCenter(geo, nil)
		local p = origin + Vector3.new(-dive.Direction.X * (dive.Reach or MT.DiveReach), dive.Direction.Y * (dive.Height or MT.DiveHeight), 0)
		local bL, bR, bTop = keeperBounds(geo)
		local fh = keeperFloorHeight(geo, dive, motion)
		local x = math.clamp(p.X, bL, bR)
		local y = fh
		if not dive.LowDive then y = math.clamp(p.Y, fh, bTop) end
		return Vector3.new(x, y, origin.Z)
	end

	local function keeperConfigure(geo, dive)
		local motion = keeperSelectMotion(geo, dive)
		dive.Motion = motion
		dive.CloseSave = 0
		local tgt = keeperTarget(geo, dive, motion)
		local origin = dive.Origin or keeperCenter(geo, nil)
		local dist = (tgt - origin).Magnitude
		local ms = dive.MoveSpeed or 15.3
		dive.Travel = math.clamp(dist / math.max(ms, 1), MT.DiveTravelMin, MT.DiveTravelMax)
		dive.LandingTime = dive.Travel + (dive.LowDive and 0 or MT.DiveFallTime)
		dive.EnvelopeTarget = tgt
		dive.Target = tgt
		return dive
	end

	-- posicao X do goleiro em t (replica KeeperSidestep.Find + Pose)
	local function keeperXAt(st, t)
		local geo = st.Geometry
		local base = keeperCenter(geo, st).X
		local hist = st.StepHistory
		local dive = st.Dive
		local epoch = 0
		if type(dive) == "table" and tonumber(dive.StartTime) then epoch = dive.StartTime end
		if type(hist) == "table" then
			for i = #hist, 1, -1 do
				local e = hist[i]
				if type(e) == "table" and type(e.Time) == "number" and e.Time <= t then
					if e.Epoch == epoch or (type(dive) == "table" and t < epoch) then
						local x = tonumber(e.X) or base
						local sp = tonumber(e.Speed) or 0
						local ex = tonumber(e.EndX) or x
						local dt = math.max(0, t - e.Time)
						local sgn = 0
						if sp > 0 then sgn = 1 elseif sp < 0 then sgn = -1 end
						return x + sgn * math.min(math.abs(sp) * dt, math.abs(ex - x))
					end
					return base
				end
			end
		end
		if type(dive) == "table" and type(dive.StartTime) == "number" and t >= dive.StartTime and typeof(dive.Origin) == "Vector3" then
			return dive.Origin.X
		end
		return base
	end

	--───────────────────────── ESTADO ──────────────────────────────────
	local function calibrate(st)
		if G13.shotSentTarget == nil then return end
		if st.AttemptId ~= G13.shotAttempt then return end
		if G13.shotCal == st.AttemptId then return end
		local shot = st.Shot
		if type(shot) ~= "table" or typeof(shot.target) ~= "Vector3" then return end
		G13.shotCal = st.AttemptId
		local d = shot.target - G13.shotSentTarget
		if math.abs(d.X) <= 6 and math.abs(d.Y) <= 6 and math.abs(d.Z) <= 0.5 then
			if d.Magnitude > 0.03 then
				G13.aimErr = Vector3.new(d.X, d.Y, 0)
			end
		end
	end

	local function accept(st)
		if G13.dead or type(st) ~= "table" then return end
		local cur = G13.state
		if cur and type(st.Version) == "number" and type(cur.Version) == "number" and st.Version < cur.Version then
			return
		end
		G13.state = st
		G13.stateAt = os.clock()
		if G13.diveAttempt ~= nil and st.AttemptId == G13.diveAttempt and st.SaveKind ~= nil and G13.saveCounted ~= G13.diveAttempt then
			G13.saveCounted = G13.diveAttempt
			G13.nSaves = G13.nSaves + 1
		end
		calibrate(st)
	end

	local okC, c1 = pcall(function()
		return remState.OnClientEvent:Connect(function(st) accept(st) end)
	end)
	if okC and c1 then G13.conns[#G13.conns + 1] = c1 end

	task.spawn(function()
		while not G13.dead do
			local ok, res = pcall(function() return remGet:InvokeServer() end)
			if ok and type(res) == "table" then accept(res) end
			task.wait(1)
		end
	end)

	--───────────────────────── AUTO CHUTE ──────────────────────────────
	local function tryShot(srvNow, now)
		local cfg = Config.G13Shot
		if not (cfg and cfg.Enabled == true) then return end
		local st = G13.state
		if type(st) ~= "table" then return end
		if st.Role ~= "Shooter" or st.Phase ~= "Ready" then return end
		if st.Shot ~= nil or st.ProductRetake then return end
		if st.Mode == "Tutorial" or st.Mode == "CornerChallenge" then return end
		if st.InputMode and st.InputMode ~= "DirectAim" then return end
		local geo = st.Geometry
		if type(geo) ~= "table" or not st.MatchId or not st.AttemptId then return end
		if G13.shotAttempt == st.AttemptId then
			if (G13.shotTries or 0) >= 3 then return end
			if now - G13.shotSentAt < 1.2 then return end
			G13.shotAttempt = nil
		end
		if now - G13.shotSentAt < 0.3 then return end
		if G13.shotTryAttempt ~= st.AttemptId then
			G13.shotTryAttempt = st.AttemptId
			G13.shotTries = 0
		end
		local lockUntil = tonumber(geo.AssistLockUntil)
		if lockUntil and srvNow < lockUntil then return end

		local kc = keeperCenter(geo, st)
		local kX = keeperXAt(st, srvNow)

		if cfg.Wait ~= false then
			if G13.readyAttempt ~= st.AttemptId then
				G13.readyAttempt = st.AttemptId
				G13.readyAt = now
			end
			local waitMax = math.clamp(tonumber(cfg.WaitMax) or 4, 0, 12)
			if math.abs(kX - kc.X) < 1.2 and (now - (G13.readyAt or now)) < waitMax then
				return
			end
		end

		local gcX = kc.X
		if typeof(geo.GoalCenter) == "Vector3" then gcX = geo.GoalCenter.X end
		local gw = tonumber(geo.GoalWidth) or TUNE.GoalWidth
		local gh = tonumber(geo.GoalHeight) or TUNE.GoalHeight
		local fy = tonumber(geo.FloorY) or 0.35
		local gz = tonumber(geo.GoalZ) or (64.09836 - TUNE.GoalDistance)
		local br = tonumber(geo.BallRadius) or TUNE.BallRadius
		local gL = tonumber(geo.GoalLeft) or (gcX - gw * 0.5)
		local gR = tonumber(geo.GoalRight) or (gcX + gw * 0.5)
		local gTop = tonumber(geo.GoalTop) or (fy + gh)
		local mX = br + 0.35
		local xL, xR = gL + mX, gR - mX
		local yLow = fy + br + 0.35
		local yHigh = gTop - br - 0.35
		local yMid = fy + gh * 0.5

		local aim = cfg.Aim or "Far"
		local wantX
		if aim == "Left" then
			wantX = xL
		elseif aim == "Right" then
			wantX = xR
		elseif aim == "Alt" then
			G13.alt = not G13.alt
			wantX = G13.alt and xL or xR
		else
			local dL, dR = math.abs(xL - kX), math.abs(xR - kX)
			if math.abs(dL - dR) < 0.3 then
				G13.alt = not G13.alt
				wantX = G13.alt and xL or xR
			else
				wantX = (dL >= dR) and xL or xR
			end
		end
		local hh = cfg.Height or "Low"
		local wantY = yLow
		if hh == "High" then wantY = yHigh elseif hh == "Mid" then wantY = yMid end
		local desired = Vector3.new(wantX, wantY, gz)

		local dxT = wantX - gcX
		local cSign = 1
		if dxT >= 0 then cSign = -1 end
		local useCurve = cfg.Curve ~= false
		local power = math.clamp((tonumber(cfg.Power) or 100) / 100, 0.3, 1)
		local samples, an = makeSamples(power, useCurve and 1 or 0, cSign)
		if not samples or not an then
			G13.note = "chute: samples invalidos"
			return
		end

		local err = G13.aimErr or Vector3.new(0, 0, 0)
		local sent = desired - err
		sent = Vector3.new(
			math.clamp(sent.X, gL + br + 0.1 - err.X, gR - br - 0.1 - err.X),
			math.clamp(sent.Y, fy + br + 0.1 - err.Y, gTop - br - 0.1 - err.Y),
			gz)

		G13.shotAttempt = st.AttemptId
		G13.shotTries = (G13.shotTries or 0) + 1
		G13.shotSentAt = now
		G13.shotSentTarget = sent
		G13.shotCal = nil
		G13.nShots = G13.nShots + 1
		G13.note = string.format("chute: alvo (%.1f, %.1f) curva %+.2f pwr %.2f", sent.X, sent.Y, an.curveInput, an.power)
		local ok = pcall(function()
			remShot:FireServer({
				MatchId = st.MatchId,
				AttemptId = st.AttemptId,
				samples = samples,
				target = sent,
			})
		end)
		if not ok then G13.note = "chute: FireServer falhou" end
	end

	--───────────────────────── AUTO DEFESA ─────────────────────────────
	local function stepDefense(srvNow)
		local cfg = Config.G13Defense
		if not (cfg and cfg.Enabled == true) then return end
		local st = G13.state
		if type(st) ~= "table" or st.Role ~= "Goalkeeper" then return end
		if st.Phase ~= "RunUp" and st.Phase ~= "Flying" and st.Phase ~= "Physics" then return end
		if st.SaveKind == "Catch" then return end
		local shot = st.Shot
		if type(shot) ~= "table" or typeof(shot.origin) ~= "Vector3" or typeof(shot.target) ~= "Vector3" then return end
		if type(shot.startTime) ~= "number" or type(shot.duration) ~= "number" then return end
		local key = tostring(st.AttemptId) .. "|" .. tostring(shot.startTime)
		if G13.diveKey == key then return end
		local geo = st.Geometry
		if type(geo) ~= "table" then return end
		local prof = st.KeeperProfile
		if type(prof) ~= "table" then return end

		local dive0 = st.Dive
		if type(dive0) == "table" and type(dive0.StartTime) == "number" then
			local land = tonumber(dive0.LandingTime)
			if not land then
				land = (tonumber(dive0.Travel) or MT.DiveTravelMax) + (dive0.LowDive and 0 or MT.DiveFallTime)
			end
			local rec = dive0.StartTime + land + MT.DiveGroundPause + MT.DiveRecovery + MT.DiveRepeatDelay
			if srvNow < rec then return end
		end

		local kc = keeperCenter(geo, st)
		local oz, tz = shot.origin.Z, shot.target.Z
		if oz - tz <= 0.5 then return end
		local scale = tonumber(geo.KeeperSizeScale) or 1
		local contactZ = kc.Z + 1.25 * scale
		local s = (oz - contactZ) / (oz - tz)
		if s <= 0.01 or s >= 1 then return end
		local cross = ownShotPos(shot, s)
		local tCross = shot.startTime + s * shot.duration
		if srvNow >= tCross then return end

		local kX = keeperXAt(st, srvNow)
		local origin = Vector3.new(kX, kc.Y, kc.Z)
		local reach0 = tonumber(prof.Reach) or (MT.DiveReach * MT.HumanDiveRangeMultiplier)
		local height0 = tonumber(prof.Height) or MT.DiveHeight
		local dx = cross.X - origin.X
		local dy = cross.Y - origin.Y

		local sx = math.abs(dx) / math.max(reach0, 0.01)
		local sy = dy / math.max(height0, 0.01)
		local low = dy <= 0.25
		if low and math.abs(dx) < 1.8 then
			-- bola praticamente no corpo do goleiro: qualquer dive teria que
			-- andar pelo menos DiveMinReachScale*Reach (~3) e sairia de cima
			-- dela; parado o corpo/maos defende.
			G13.diveKey = key
			G13.diveAttempt = st.AttemptId
			G13.note = string.format("defesa: bola no corpo (dx %.2f) - sem dive", dx)
			return
		end
		local sc = sx
		if not low then sc = math.max(sx, sy) end
		local power = math.clamp((sc - MT.DiveMinReachScale) / (1 - MT.DiveMinReachScale), 0, 1)
		local sp = MT.DiveMinReachScale + (1 - MT.DiveMinReachScale) * power
		local reachP = reach0 * sp
		local heightP = height0 * sp
		local dirX, dirY
		if low then
			dirY = 0
			dirX = 1
			if dx >= 0 then dirX = -1 end
		else
			dirX = -dx / math.max(reachP, 0.01)
			dirY = dy / math.max(heightP, 0.01)
			local m = math.max(math.abs(dirX), math.abs(dirY))
			if m > 1 then dirX = dirX / m; dirY = dirY / m end
			if dirY <= MT.LowDiveUpwardTolerance then
				dirY = MT.LowDiveUpwardTolerance + 0.01
				local mx = math.max(math.abs(dirX), dirY)
				if mx > 0 then dirX = dirX / mx; dirY = dirY / mx end
			end
		end

		local dragMag = MT.DiveThreshold + (0.6 - MT.DiveThreshold) * power
		-- o server tira o Power do |Drag| (KeeperPullMath.Strength) e a
		-- Direction do Drag normalizado por Chebyshev; (dirX, dirY) tem
		-- Chebyshev 1 mas nao e unitario -> normaliza na euclidiana antes
		-- de multiplicar pelo modulo, senao o Power sai maior que o pedido.
		local dn = math.sqrt(dirX * dirX + dirY * dirY)
		if dn < 0.000001 then dn = 1 end
		local drag = Vector2.new(dirX / dn * dragMag, -dirY / dn * dragMag)
		local dive = {
			Direction = Vector2.new(dirX, dirY),
			LowDive = low,
			Power = power,
			Speed = power,
			Reach = reachP,
			Height = heightP,
			MoveSpeed = (tonumber(prof.MoveSpeed) or 15.3) * (MT.DiveStrokePaceLow + (MT.DiveStrokePaceHigh - MT.DiveStrokePaceLow) * power),
			Origin = origin,
			InputMode = "ContextSwipe",
		}
		keeperConfigure(geo, dive)

		local lead = math.clamp(tonumber(cfg.Lead) or 0.05, 0, 0.2)
		local tSend = tCross - dive.Travel - lead
		local contactStart = math.min(dive.Travel * MT.GloveContactStart, MT.KeeperLeadReachTime)
		local contactHold = MT.GloveContactHold
		if srvNow >= tCross - contactStart then return end
		if srvNow < tSend then return end
		if (tCross - srvNow) > dive.Travel + contactHold + 0.06 then return end

		G13.diveKey = key
		G13.diveAttempt = st.AttemptId
		G13.diveSentAt = srvNow
		G13.divePlan = { drag = drag, travel = dive.Travel, tCross = tCross, cross = cross, power = power, low = low,
			originX = origin.X, target = dive.Target }
		G13.nDives = G13.nDives + 1
		G13.note = string.format("defesa: cross (%.1f, %.1f) travel %.2f pwr %.2f %s", cross.X, cross.Y, dive.Travel, power, low and "baixo" or "alto")
		remDive:FireServer({
			MatchId = st.MatchId,
			AttemptId = st.AttemptId,
			Drag = drag,
			ReleasedAt = srvNow,
		})
	end

	--───────────────────────── ESP TRAJETORIA ──────────────────────────
	local function hideTraj()
		local g = G13.traj
		if not g then return end
		for i = 1, #g.lines do
			if g.lines[i] then g.lines[i].Visible = false end
		end
		if g.mark then g.mark.Visible = false end
		if g.cross then g.cross.Visible = false end
	end

	local function trajObjs()
		local g = G13.traj
		if g then return g end
		g = { lines = {}, mark = nil, cross = nil }
		local okD = pcall(function() return Drawing ~= nil end)
		if not (okD and Drawing) then return nil end
		for i = 1, 28 do
			local ok, ln = pcall(function() return Drawing.new("Line") end)
			if ok and ln then
				ln.Thickness = 2.2
				ln.Transparency = 1
				ln.Visible = false
				g.lines[i] = ln
			end
		end
		local okM, c = pcall(function() return Drawing.new("Circle") end)
		if okM and c then
			c.Thickness = 2
			c.Filled = false
			c.NumSides = 20
			c.Radius = 9
			c.Visible = false
			g.mark = c
		end
		local okC, c2 = pcall(function() return Drawing.new("Circle") end)
		if okC and c2 then
			c2.Thickness = 2
			c2.Filled = false
			c2.NumSides = 4
			c2.Radius = 8
			c2.Visible = false
			g.cross = c2
		end
		G13.traj = g
		return g
	end

	local function drawTraj(st)
		local cfg = Config.G13Traj
		local shot = type(st) == "table" and st.Shot or nil
		if not (cfg and cfg.Enabled == true) or type(shot) ~= "table" or typeof(shot.origin) ~= "Vector3" or typeof(shot.target) ~= "Vector3" then
			hideTraj()
			return
		end
		local g = trajObjs()
		if not g then return end
		local color = Color3.fromRGB(80, 220, 255)
		if st.Role == "Goalkeeper" then color = Color3.fromRGB(255, 150, 40) end
		local prev = nil
		local used = 0
		local N = 28
		for i = 0, N do
			local s = i / N
			local okP, p = pcall(ownShotPos, shot, s)
			if okP and typeof(p) == "Vector3" then
				local sp, okS = worldToScreen(p, false)
				if okS and sp then
					if prev then
						used = used + 1
						local ln = g.lines[used]
						if ln then
							ln.From = toDraw(prev)
							ln.To = toDraw(sp)
							ln.Color = color
							ln.Visible = true
						end
					end
					prev = sp
				else
					prev = nil
				end
			else
				prev = nil
			end
		end
		for i = used + 1, #g.lines do
			if g.lines[i] then g.lines[i].Visible = false end
		end
		if g.mark then
			if cfg.Mark ~= false then
				local sp, okS = worldToScreen(shot.target, false)
				if okS and sp then
					g.mark.Position = toDraw(sp)
					g.mark.Color = color
					g.mark.Visible = true
				else
					g.mark.Visible = false
				end
			else
				g.mark.Visible = false
			end
		end
		if g.cross then
			local geo = st.Geometry
			local crossPos = nil
			if type(geo) == "table" then
				local kc = keeperCenter(geo, st)
				local oz, tz = shot.origin.Z, shot.target.Z
				if oz and tz and oz - tz > 0.5 then
					local s = (oz - (kc.Z + 1.25 * (tonumber(geo.KeeperSizeScale) or 1))) / (oz - tz)
					if s > 0.01 and s < 0.99 then
						local okP, p = pcall(ownShotPos, shot, s)
						if okP then crossPos = p end
					end
				end
			end
			if crossPos then
				local sp, okS = worldToScreen(crossPos, false)
				if okS and sp then
					g.cross.Position = toDraw(sp)
					g.cross.Color = Color3.fromRGB(255, 235, 90)
					g.cross.Visible = true
				else
					g.cross.Visible = false
				end
			else
				g.cross.Visible = false
			end
		end
	end

	--───────────────────────── LOOP ────────────────────────────────────
	function G13.onFrame()
		if G13.dead then return end
		local okT, srvNow = pcall(function() return workspace:GetServerTimeNow() end)
		if not okT or type(srvNow) ~= "number" then srvNow = os.clock() end
		local now = os.clock()
		local ok1 = pcall(tryShot, srvNow, now)
		local ok2 = pcall(stepDefense, srvNow)
		pcall(drawTraj, G13.state)
		if not ok1 then G13.note = "erro chute" end
		if not ok2 then G13.note = "erro defesa" end
	end

	function G13.shutdown()
		G13.dead = true
		for i = 1, #G13.conns do
			pcall(function() G13.conns[i]:Disconnect() end)
		end
		G13.conns = {}
		local g = G13.traj
		if g then
			for i = 1, #g.lines do
				if g.lines[i] then pcall(function() g.lines[i]:Remove() end) end
			end
			if g.mark then pcall(function() g.mark:Remove() end) end
			if g.cross then pcall(function() g.cross:Remove() end) end
		end
		G13.traj = nil
	end
end)()

--══════════════════════════════════════════════════════════════════════
-- JOGO 14 (placeId 11379739543): Timebomb Duels [Alpha] — hitbox expander
--   Dump do cliente: personagens R6 em workspace.Characters (Head/Torso/
--   Left Arm/Right Arm/Left Leg/Right Leg + HumanoidRootPart + FakeRoot).
--   A regra de hitbox do proprio jogo (CharacterAppearanceController
--   .isHitbox) e: filho direto do character com Humanoid:GetLimb(part)
--   ~= Enum.Limb.Unknown, ou parte filha de Tool com "Handle" no nome
--   (BombHandle). O "Show Hitbox Outlines" do jogo desenha o contorno
--   nessas mesmas partes (jogador + bomba).
--   O passe da bomba e do servidor: nao ha remote de passe no dump. O
--   cliente manda a propria posicao no CharacterReplicator.UpdateCFrame a
--   60Hz (so HRP.CFrame) e o personagem do proprio jogador e fisica normal
--   client-owned (Humanoid default). Size/CanTouch/CanQuery nao replicam
--   (os "hitbox expander" da comunidade que foram abertos sao so isso:
--   escala local, igual a esta). Teste ao vivo: escalar as partes de
--   verdade (mesmo com CanCollide=false) virava parede invisivel no
--   cliente, e mover o BombHandle local nao registrava passe. O expander
--   agora e so clone:
--     - cria um clone "<Nome>_Visual" invisivel, x fator, sem colisao/
--       query/touch, massless, soldado (WeldConstraint) na parte-hitbox
--       dos OUTROS jogadores e dos dummies; a parte ORIGINAL nao e tocada
--       (aparencia, colisao e toque iguais aos do jogo);
--     - so propriedades locais: nada disso replica pro servidor.
--   Hitbox da bomba (Reach): o unico canal de posicao cliente->servidor
--   e o UpdateCFrame (UnreliableRemoteEvent): buffer de 19 bytes
--   = f32 clock + X/Y/Z 24-bit fixos (x128) + 3 f16 do eixo*angulo.
--   Com a bomba na mao e um alvo dentro de ReachRange, o payload desse
--   pacote sai com o CFrame do HRP do alvo (hook no FireServer do remote
--   troca o buffer; se o controller do jogo nao estiver rodando, o pacote
--   e enviado na mao a ~60Hz). O personagem NAO se move no cliente. Sem
--   alvo no alcance os pacotes voltam ao normal.
--   Restaura tudo ao desligar, na morte (antes do ragdoll clonar o
--   character) e quando a parte sai do personagem (Tool desequipada).
--   HumanoidRootPart/FakeRoot intactos (nao sao hitbox no jogo). Contorno
--   opcional = BoxHandleAdornment no gethui/CoreGui.
--   ESP: so com o jogador NA PARTIDA (player.Data Status = InDuel/InFFA)
--   e so inimigos: no duelo, slots do lado oposto da arena (Slots.Left/
--   Right -> Data.Alive=true -> Data.Player.Value); no FFA (arena com tag
--   "FFA"), os outros players com Status="InFFA" e ActiveArena.Value ==
--   a minha arena. Box/Tracer/Highlight/Nome+distancia (Drawing).
--══════════════════════════════════════════════════════════════════════
;(function()
	if not NYX_IS_G14 then return end

	local G14 = {
		dead = false,
		conns = {},
		entries = {},
		clones = {},
		watched = {},
		esp = {},
		espCount = 0,
		reachActive = false,
		reachOk = 0,
		lastScan = -10,
		tracked = 0,
		note = "",
	}
	_G.__NyxG14 = G14

	-- o clone visual fica so com o que desenha (decal/mesh/surface)
	local KEEP = {
		Decal = true,
		Texture = true,
		SurfaceAppearance = true,
		SpecialMesh = true,
		FileMesh = true,
	}

	local function cfg()
		local c = Config.G14Hit
		if type(c) ~= "table" then
			c = { Enabled = false, Scale = 6, Dummies = true, Outline = false, Reach = true, ReachRange = 10 }
			Config.G14Hit = c
		end
		return c
	end

	local function espCfg()
		local e = Config.G14Esp
		if type(e) ~= "table" then
			e = { Enabled = false, Box = true, Tracer = true, Highlight = false, Info = true }
			Config.G14Esp = e
		end
		return e
	end

	local function guiParent()
		local ok, h = pcall(function() return gethui and gethui() end)
		if ok and h then return h end
		local ok2, cg = pcall(function() return game:GetService("CoreGui") end)
		if ok2 and cg then return cg end
		return Workspace.CurrentCamera
	end

	-- mesma regra do isHitbox do jogo (CharacterAppearanceController)
	local function isHitboxPart(part, character)
		local parent = part.Parent
		if parent == character then
			local hum = character:FindFirstChildOfClass("Humanoid")
			if hum == nil then return false end
			local ok, limb = pcall(function() return hum:GetLimb(part) end)
			return ok and limb ~= Enum.Limb.Unknown
		end
		if parent ~= nil and parent:IsA("Tool") then
			return string.find(part.Name, "Handle", 1, true) ~= nil
		end
		return false
	end

	-- tira do clone joints, constraints, attachments, emissores, sons e UI:
	-- um Motor6D/constraint copiado continuaria ativo sobre as partes originais
	local function stripClone(vis)
		local ok, list = pcall(function() return vis:GetDescendants() end)
		if not ok or type(list) ~= "table" then return end
		for i = #list, 1, -1 do
			local d = list[i]
			if not KEEP[d.ClassName] then
				pcall(function() d:Destroy() end)
			end
		end
	end

	-- o contorno usa o clone escalado (o retangulo do hitbox expandido)
	local function makeBox(part, e)
		local vis = e.vis
		if vis == nil or vis.Parent == nil then return end
		local ok, box = pcall(function()
			local b = Instance.new("BoxHandleAdornment")
			b.Name = "NyxG14Box"
			b.Adornee = vis
			b.AlwaysOnTop = true
			b.ZIndex = 5
			b.Color3 = Color3.fromRGB(255, 70, 70)
			b.Transparency = 0.65
			b.Size = vis.Size + Vector3.new(0.06, 0.06, 0.06)
			b.Parent = guiParent()
			return b
		end)
		if ok then e.box = box end
	end

	-- reeplica o tamanho do clone quando o slider muda (a original intacta)
	local function applyScale(e, k)
		e.scale = k
		local vis = e.vis
		if vis ~= nil and vis.Parent ~= nil then
			pcall(function() vis.Size = e.origSize * k end)
			if e.box ~= nil then
				pcall(function() e.box.Size = e.origSize * k + Vector3.new(0.06, 0.06, 0.06) end)
			end
		end
	end

	-- a parte original nunca foi alterada: so apaga o clone/contorno
	local function restoreEntry(part, e)
		if e.box ~= nil then
			pcall(function() e.box:Destroy() end)
			e.box = nil
		end
		if e.vis ~= nil then
			G14.clones[e.vis] = nil
			pcall(function() e.vis:Destroy() end)
			e.vis = nil
		end
	end

	local function restoreChar(char)
		for part, e in pairs(G14.entries) do
			if e.char == char then
				restoreEntry(part, e)
				G14.entries[part] = nil
			end
		end
	end

	-- Hitbox = clone invisivel do tamanho original * k, sem colisao/query/
	-- touch, soldado na parte original. Escalar a propria parte mudava a
	-- colisao local e virava parede invisivel; aqui a original fica intacta.
	local function expandPart(part, character, k)
		if G14.entries[part] ~= nil then return end
		local okS, origSize = pcall(function() return part.Size end)
		if not okS or typeof(origSize) ~= "Vector3" then return end
		local okC, vis = pcall(function() return part:Clone() end)
		if not okC or vis == nil or not vis:IsA("BasePart") then return end
		stripClone(vis)
		vis.Name = part.Name .. "_Visual"
		vis.Anchored = false
		vis.CanCollide = false
		vis.CanTouch = false
		vis.CanQuery = false
		vis.Massless = true
		vis.CastShadow = false
		vis.Transparency = 1
		vis.Size = origSize * k
		local okP = pcall(function()
			vis.CFrame = part.CFrame
			vis.Parent = character
		end)
		if not okP then
			pcall(function() vis:Destroy() end)
			return
		end
		local okW = pcall(function()
			local w = Instance.new("WeldConstraint")
			w.Name = "NyxG14Visual"
			w.Part0 = part
			w.Part1 = vis
			w.Parent = vis
		end)
		if not okW then
			pcall(function() vis:Destroy() end)
			return
		end
		G14.entries[part] = {
			char = character,
			origSize = origSize,
			vis = vis,
			box = nil,
			scale = k,
		}
		G14.clones[vis] = true
	end

	-- os OUTROS jogadores de workspace.Characters (+ dummies de treino em
	-- workspace.Dummies, se ligado). O proprio personagem nunca entra.
	local function eachTarget(fn, wantDummies)
		local cf = Workspace:FindFirstChild("Characters")
		if cf ~= nil then
			local okC, list = pcall(function() return cf:GetChildren() end)
			if okC and type(list) == "table" then
				for i = 1, #list do
					local m = list[i]
					if m:IsA("Model") then
						local plr = Players:GetPlayerFromCharacter(m)
						if plr ~= nil and plr ~= LocalPlayer then fn(m) end
					end
				end
			end
		end
		if wantDummies then
			local d = Workspace:FindFirstChild("Dummies")
			if d ~= nil then
				local okD, list = pcall(function() return d:GetChildren() end)
				if okD and type(list) == "table" then
					for i = 1, #list do
						local m = list[i]
						if m:IsA("Model") and m:FindFirstChildOfClass("Humanoid") ~= nil then fn(m) end
					end
				end
			end
		end
	end

	local function isValidEntry(part, e, wantDummies)
		local char = e.char
		if char == nil or char.Parent == nil then return false end
		if part.Parent == nil or not part:IsDescendantOf(char) then return false end
		local holder = char.Parent
		local okTarget = false
		if holder == Workspace:FindFirstChild("Characters") then
			local plr = Players:GetPlayerFromCharacter(char)
			okTarget = plr ~= nil and plr ~= LocalPlayer
		elseif wantDummies then
			local d = Workspace:FindFirstChild("Dummies")
			okTarget = d ~= nil and holder == d
		end
		if not okTarget then return false end
		local hum = char:FindFirstChildOfClass("Humanoid")
		if hum == nil or hum.Health <= 0 then return false end
		return isHitboxPart(part, char)
	end

	-- Humanoid.Died: restaura na hora, antes do CreateDeathRagdoll clonar
	-- o character (o ragdoll e feito com p54:Clone() no cliente)
	local function hookChar(char)
		local hum = char:FindFirstChildOfClass("Humanoid")
		if hum == nil then return end
		local rec = G14.watched[char]
		if rec ~= nil then
			if rec.hum == hum and rec.conn ~= nil then return end
			if rec.conn ~= nil then pcall(function() rec.conn:Disconnect() end) end
		end
		local ok, conn = pcall(function()
			return hum.Died:Connect(function()
				pcall(restoreChar, char)
			end)
		end)
		G14.watched[char] = { hum = hum, conn = (ok and conn) or nil }
	end

	local function refresh()
		local c = cfg()
		if G14.dead or c.Enabled ~= true then
			for part, e in pairs(G14.entries) do
				restoreEntry(part, e)
				G14.entries[part] = nil
			end
			G14.tracked = 0
			return
		end
		local k = tonumber(c.Scale) or 6
		k = math.floor(k + 0.5)
		if k < 2 then k = 2 elseif k > 15 then k = 15 end
		local wantOutline = c.Outline == true
		local wantDummies = c.Dummies == true

		-- entradas atuais: valida, reaplica a escala do clone e o contorno
		for part, e in pairs(G14.entries) do
			local okV, valid = pcall(isValidEntry, part, e, wantDummies)
			if okV and valid and e.vis ~= nil and e.vis.Parent ~= nil then
				if e.scale ~= k then applyScale(e, k) end
				if wantOutline then
					if e.box == nil then makeBox(part, e) end
					if e.box ~= nil then
						pcall(function() e.box.Size = e.origSize * e.scale + Vector3.new(0.06, 0.06, 0.06) end)
					end
				elseif e.box ~= nil then
					pcall(function() e.box:Destroy() end)
					e.box = nil
				end
			else
				restoreEntry(part, e)
				G14.entries[part] = nil
			end
		end

		-- watched: solta conexao de character que sumiu
		for char, rec in pairs(G14.watched) do
			if char.Parent == nil then
				if rec.conn ~= nil then pcall(function() rec.conn:Disconnect() end) end
				G14.watched[char] = nil
			end
		end

		-- personagens alvo: expande o que ainda nao esta na tabela
		eachTarget(function(char)
			if G14.watched[char] == nil then hookChar(char) end
			local hum = char:FindFirstChildOfClass("Humanoid")
			if hum == nil or hum.Health <= 0 then return end
			local okD, list = pcall(function() return char:GetDescendants() end)
			if not okD or type(list) ~= "table" then return end
			for i = 1, #list do
				local p = list[i]
				if G14.entries[p] == nil and p:IsA("BasePart") and isHitboxPart(p, char) then
					expandPart(p, char, k)
				end
			end
		end, wantDummies)

		local n = 0
		for _ in pairs(G14.entries) do n = n + 1 end
		G14.tracked = n
	end

	--───────────────────────── ESP (so na partida) ──────────────────────
	-- Estado replicado que o proprio jogo usa:
	--   player.Data (filho do Player): atributo Status = "None"/"InDuel"/
	--     "InFFA"; ObjectValue ActiveArena (arena atual); ObjectValue Slot
	--     (assento do duelo -> slot.Parent e "Left" ou "Right").
	--   arena (workspace.Arenas, tag "Arena"): tag "FFA" no modo FFA;
	--     Slots.Left["1".."4"]/Right -> Data (attr Alive, ObjectValue Player).
	-- verde-limao: o contorno de hitbox do jogo e vermelho e o cenario e
	-- cinza/escuro; verde claro salta aos olhos em qualquer mapa.
	local ESP_COLOR = Color3.fromRGB(110, 255, 70)

	local function hasFFATag(arena)
		local ok, r = pcall(function() return arena:HasTag("FFA") end)
		return ok and r == true
	end

	-- nil = fora da partida; {} = na partida sem inimigo vivo
	local function enemyPlayers()
		local meData = LocalPlayer:FindFirstChild("Data")
		if meData == nil then return nil end
		local status = meData:GetAttribute("Status")
		if status ~= "InDuel" and status ~= "InFFA" then return nil end
		local av = meData:FindFirstChild("ActiveArena")
		local arena = nil
		if av ~= nil then arena = av.Value end
		if arena == nil then return nil end

		local list = {}
		local seen = {}
		local function add(plr)
			if plr ~= nil and plr ~= LocalPlayer and not seen[plr] then
				seen[plr] = true
				list[#list + 1] = plr
			end
		end

		if status == "InFFA" or hasFFATag(arena) then
			for _, plr in ipairs(Players:GetPlayers()) do
				local d = plr:FindFirstChild("Data")
				if d ~= nil and d:GetAttribute("Status") == "InFFA" then
					local pav = d:FindFirstChild("ActiveArena")
					if pav ~= nil and pav.Value == arena then add(plr) end
				end
			end
			return list
		end

		-- duelo: slots do lado oposto
		local sv = meData:FindFirstChild("Slot")
		local mySlot = nil
		if sv ~= nil then mySlot = sv.Value end
		local mySide = nil
		if mySlot ~= nil and mySlot.Parent ~= nil then mySide = mySlot.Parent.Name end
		if mySide ~= "Left" and mySide ~= "Right" then return list end
		local enemySide = (mySide == "Left") and "Right" or "Left"
		local slots = arena:FindFirstChild("Slots")
		local side = nil
		if slots ~= nil then side = slots:FindFirstChild(enemySide) end
		if side == nil then return list end
		for _, slot in ipairs(side:GetChildren()) do
			local sd = slot:FindFirstChild("Data")
			if sd ~= nil and sd:GetAttribute("Alive") == true then
				local pv = sd:FindFirstChild("Player")
				if pv ~= nil then add(pv.Value) end
			end
		end
		return list
	end

	local function destroyEspObj(plr)
		local obj = G14.esp[plr]
		if obj == nil then return end
		if obj.box ~= nil then pcall(function() obj.box:Remove() end) end
		if obj.tracer ~= nil then pcall(function() obj.tracer:Remove() end) end
		if obj.info ~= nil then pcall(function() obj.info:Remove() end) end
		if obj.hl ~= nil then pcall(function() obj.hl:Destroy() end) end
		G14.esp[plr] = nil
	end

	local function makeEspObj(plr)
		local obj = {}
		pcall(function()
			local b = Drawing.new("Square")
			b.Thickness = 2
			b.Filled = false
			b.Color = ESP_COLOR
			b.Visible = false
			obj.box = b
			local t = Drawing.new("Line")
			t.Thickness = 2
			t.Color = ESP_COLOR
			t.Visible = false
			obj.tracer = t
			local i = Drawing.new("Text")
			i.Size = 14
			i.Center = false
			i.Outline = true
			i.OutlineColor = Color3.fromRGB(0, 0, 0)
			i.Color = ESP_COLOR
			i.Text = ""
			i.Visible = false
			obj.info = i
		end)
		local okH, hl = pcall(function()
			local h = Instance.new("Highlight")
			h.Name = "NyxG14HL"
			h.FillColor = ESP_COLOR
			h.OutlineColor = ESP_COLOR
			h.FillTransparency = 1
			h.OutlineTransparency = 0
			h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			h.Enabled = false
			h.Parent = guiParent()
			return h
		end)
		if okH then obj.hl = hl end
		G14.esp[plr] = obj
		return obj
	end

	-- box pela silhueta do corpo: pula os clones invisiveis do hitbox
	-- expander (G14.clones); as partes originais ficam com o tamanho real
	local function g14Bounds(char)
		local minX, minY = math.huge, math.huge
		local maxX, maxY = -math.huge, -math.huge
		local found = false
		local okC, parts = pcall(function() return char:GetChildren() end)
		if not okC or type(parts) ~= "table" then return nil end
		for i = 1, #parts do
			local part = parts[i]
			if part:IsA("BasePart") and G14.clones[part] ~= true then
				local cf = part.CFrame
				local half = part.Size * 0.5
				for _, sx in ipairs({ -1, 1 }) do
					for _, sy in ipairs({ -1, 1 }) do
						for _, sz in ipairs({ -1, 1 }) do
							local world = cf * Vector3.new(sx * half.X, sy * half.Y, sz * half.Z)
							local sp = Camera:WorldToViewportPoint(world)
							if sp.Z > 0 then
								found = true
								if sp.X < minX then minX = sp.X end
								if sp.X > maxX then maxX = sp.X end
								if sp.Y < minY then minY = sp.Y end
								if sp.Y > maxY then maxY = sp.Y end
							end
						end
					end
				end
			end
		end
		if not found then return nil end
		return minX, minY, maxX, maxY
	end

	local function espFrame()
		local e = espCfg()
		local on = e.Enabled == true
		local list = nil
		if on then list = enemyPlayers() end

		local targets = {}
		if list ~= nil then
			for i = 1, #list do
				local plr = list[i]
				local ch = getCharacter(plr)
				if ch ~= nil then targets[plr] = ch end
			end
		end

		for plr, obj in pairs(G14.esp) do
			if targets[plr] == nil then
				if obj.box ~= nil then obj.box.Visible = false end
				if obj.tracer ~= nil then obj.tracer.Visible = false end
				if obj.info ~= nil then obj.info.Visible = false end
				if obj.hl ~= nil then obj.hl.Enabled = false end
			end
		end

		if list == nil then
			G14.espCount = 0
			return
		end

		local n = 0
		local vp = Camera.ViewportSize
		for plr, ch in pairs(targets) do
			local obj = G14.esp[plr]
			if obj == nil then obj = makeEspObj(plr) end
			n = n + 1

			local minX, minY, maxX, maxY = g14Bounds(ch)
			if e.Box == true and minX ~= nil and obj.box ~= nil then
				obj.box.Position = toDraw(Vector2.new(minX, minY))
				obj.box.Size = Vector2.new(maxX - minX, maxY - minY)
				obj.box.Visible = true
			elseif obj.box ~= nil then
				obj.box.Visible = false
			end

			local head = ch:FindFirstChild("Head") or ch:FindFirstChild("HumanoidRootPart")
			local sp, okS = nil, false
			if head ~= nil then sp, okS = worldToScreen(head.Position, false) end
			if e.Tracer == true and okS and sp ~= nil and obj.tracer ~= nil then
				obj.tracer.From = toDraw(Vector2.new(vp.X * 0.5, vp.Y))
				obj.tracer.To = toDraw(sp)
				obj.tracer.Visible = true
			elseif obj.tracer ~= nil then
				obj.tracer.Visible = false
			end

			if e.Info == true and minX ~= nil and obj.info ~= nil then
				local root = ch:FindFirstChild("HumanoidRootPart") or head
				local dist = 0
				if root ~= nil then
					dist = (root.Position - Camera.CFrame.Position).Magnitude
				end
				obj.info.Text = string.format("%s | %dm", plr.Name, math.floor(dist + 0.5))
				obj.info.Position = toDraw(Vector2.new(minX, minY - 15))
				obj.info.Visible = true
			elseif obj.info ~= nil then
				obj.info.Visible = false
			end

			if e.Highlight == true and obj.hl ~= nil then
				if obj.hl.Adornee ~= ch then obj.hl.Adornee = ch end
				obj.hl.Enabled = true
			elseif obj.hl ~= nil then
				obj.hl.Enabled = false
			end
		end
		G14.espCount = n
	end

	--──────────────── HITBOX DA BOMBA (alcance real) ─────────────────
	-- O passe e validado no servidor e o cliente nao tem remote de passe.
	-- O unico canal de posicao cliente->servidor e o CharacterReplicator.
	-- UpdateCFrame (UnreliableRemoteEvent, 60Hz, so HRP.CFrame): o buffer
	-- (writeFromClient) tem 19 bytes = f32 clock [0..3] + X/Y/Z fixos de
	-- 24 bits (x128, [4..6]/[7..9]/[10..12]) + 3 f16 do eixo*angulo
	-- ([13..14]/[15..16]/[17..18]). Com a bomba na mao e um inimigo dentro
	-- de ReachRange, o payload dessa stream sai com o CFrame do HRP do
	-- alvo: o servidor ve o contato e registra o passe. O teu personagem
	-- NAO se move no teu cliente (o hook so troca o buffer do pacote que o
	-- controller do jogo ja manda; se o controller nao estiver rodando
	-- ("ReplicationTestEnabled" off), o pacote e enviado na mao a ~60Hz).
	-- Sem alvo no alcance os pacotes voltam ao normal. Se a bomba sai do
	-- nosso character com o spoof ativo conta em G14.reachOk.
	local spoof = {
		active = false,
		buf = nil,
		seen = 0,
		lastSend = 0,
		selfSend = false,
		remote = nil,
	}
	local myCharRef = nil
	local hookInstalled = false
	local hookTried = false
	local hookOldName = nil

	-- Tool da bomba equipada no personagem (Tool com BombHandle dentro)
	local function bombToolOf(char)
		if char == nil then return nil, nil end
		local ok, list = pcall(function() return char:GetChildren() end)
		if not ok or type(list) ~= "table" then return nil, nil end
		for i = 1, #list do
			local t = list[i]
			if t:IsA("Tool") then
				local okH, h = pcall(function() return t:FindFirstChild("BombHandle", true) end)
				if okH and h ~= nil then return t, h end
			end
		end
		return nil, nil
	end

	-- inimigos vivos da partida + dummies de treino dentro do alcance
	local function reachTargets(myPos, range)
		local out = {}
		local list = enemyPlayers()
		if list ~= nil then
			for i = 1, #list do
				local ch = getCharacter(list[i])
				if ch ~= nil then
					local hrp = ch:FindFirstChild("HumanoidRootPart")
					if hrp ~= nil then
						local d = (hrp.Position - myPos).Magnitude
						if d <= range then
							out[#out + 1] = { ch = ch, hrp = hrp, d = d }
						end
					end
				end
			end
		end
		if cfg().Dummies == true then
			local folder = Workspace:FindFirstChild("Dummies")
			if folder ~= nil then
				local ok, ds = pcall(function() return folder:GetChildren() end)
				if ok and type(ds) == "table" then
					for i = 1, #ds do
						local m = ds[i]
						if m:IsA("Model") then
							local hum = m:FindFirstChildOfClass("Humanoid")
							local hrp = m:FindFirstChild("HumanoidRootPart")
							if hum ~= nil and hrp ~= nil and hum.Health > 0 then
								local d = (hrp.Position - myPos).Magnitude
								if d <= range then
									out[#out + 1] = { ch = m, hrp = hrp, d = d }
								end
							end
						end
					end
				end
			end
		end
		table.sort(out, function(a, b) return a.d < b.d end)
		return out
	end

	local function findUpdateRemote()
		local ok, r = pcall(function()
			local rem = ReplicatedStorage:FindFirstChild("Remotes")
			if rem == nil then return nil end
			local cr = rem:FindFirstChild("CharacterReplicator")
			if cr == nil then return nil end
			return cr:FindFirstChild("UpdateCFrame")
		end)
		if ok then return r end
		return nil
	end

	-- f16 igual ao writef16 do BufferUtils do jogo
	local function writeF16(b, off, x)
		if x > 65504 then
			buffer.writeu16(b, off, 31744)
			return
		elseif x < -65504 then
			buffer.writeu16(b, off, 64512)
			return
		elseif x ~= x then
			buffer.writeu16(b, off, 64513)
			return
		elseif x == 0 then
			buffer.writeu16(b, off, 0)
			return
		end
		local a = math.abs(x)
		local lg = math.log(a, 2)
		local sc = 2 ^ (math.floor(lg) - 10)
		local v = a / sc
		local v8 = math.floor(v) * sc
		local m, e2 = math.frexp(v8)
		local ex = e2 + 14
		local frac
		if ex <= 0 then
			frac = m * 1024 / 2 ^ math.abs(ex)
		else
			frac = m * 2048
		end
		local bits = (math.floor(frac + 0.5) % 1024) + math.max(ex, 0) * 1024 + (x < 0 and 32768 or 0)
		buffer.writeu16(b, off, bits)
	end

	-- coordenada fixa de 24 bits: floor(v*128) mod 2^24 (little endian)
	local function writeFixed(b, off, v)
		local q = math.floor(v * 128 + 16777216) % 16777216
		buffer.writeu8(b, off, q % 256)
		buffer.writeu16(b, off + 1, math.floor(q / 256) % 65536)
	end

	-- CFrame no formato do writeCFrame do jogo (15 bytes)
	local function encodeCFrame(b, off, cf)
		local pos = cf.Position
		writeFixed(b, off, pos.X)
		writeFixed(b, off + 3, pos.Y)
		writeFixed(b, off + 6, pos.Z)
		local axis, angle = cf:ToAxisAngle()
		writeF16(b, off + 9, axis.X * angle)
		writeF16(b, off + 11, axis.Y * angle)
		writeF16(b, off + 13, axis.Z * angle)
	end

	-- hook no FireServer do UpdateCFrame: com o spoof ativo, troca o
	-- payload pelo buffer com o CFrame do alvo e mantem o timestamp do
	-- pacote original. Dentro do hook nao pode chamar metodo em Instance.
	local function installHook()
		if hookInstalled or not (hookmetamethod and getnamecallmethod) then return end
		pcall(function()
			local old
			old = hookmetamethod(game, "__namecall", function(self, ...)
				if getnamecallmethod() == "FireServer" and self == spoof.remote then
					local ch, payload = ...
					if ch ~= nil and ch == myCharRef and not spoof.selfSend then
						spoof.seen = os.clock()
						if spoof.active and spoof.buf ~= nil and type(payload) == "buffer" and buffer.len(payload) >= 4 then
							buffer.copy(spoof.buf, 0, payload, 0, 4)
							return old(self, ch, spoof.buf)
						end
					end
				end
				return old(self, ...)
			end)
			hookOldName = old
			hookInstalled = true
		end)
	end

	local function reachStep()
		local c = cfg()
		local now = os.clock()
		local char = LocalPlayer.Character
		myCharRef = char
		local hrp, hum = nil, nil
		if char ~= nil then
			hrp = char:FindFirstChild("HumanoidRootPart")
			hum = char:FindFirstChildOfClass("Humanoid")
		end
		local alive = hum ~= nil and hum.Health > 0 and hrp ~= nil
		local bomb, h = nil, nil
		if alive then bomb, h = bombToolOf(char) end
		if spoof.remote == nil then spoof.remote = findUpdateRemote() end

		local reach = tonumber(c.ReachRange) or 10
		if reach < 3 then reach = 3 elseif reach > 40 then reach = 40 end
		local want = c.Enabled == true and c.Reach ~= false

		local wasActive = spoof.active
		local noBomb = (bomb == nil or h == nil)
		if not want or not alive or noBomb or hrp == nil then
			if wasActive and noBomb and alive then
				-- a bomba saiu do nosso character: o passe registrou
				G14.reachOk = (G14.reachOk or 0) + 1
			end
			spoof.active = false
			spoof.target = nil
			return
		end
		local list = reachTargets(hrp.Position, reach)
		if #list == 0 then
			spoof.active = false
			spoof.target = nil
			return
		end
		local tg = list[1]
		spoof.active = true
		spoof.target = tg.ch
		if spoof.remote == nil then spoof.remote = findUpdateRemote() end
		if not hookInstalled and not hookTried then
			hookTried = true
			installHook()
		end
		local okCf, cf = pcall(function() return tg.hrp.CFrame end)
		if not okCf or cf == nil then return end
		local b = spoof.buf
		if b == nil then
			local okB, nb = pcall(function() return buffer.create(19) end)
			if not okB or nb == nil then return end
			b = nb
			spoof.buf = b
		end
		local okE = pcall(function()
			buffer.writef32(b, 0, now)
			encodeCFrame(b, 4, cf)
		end)
		if not okE then return end
		if spoof.remote == nil then return end
		-- controller do jogo inativo: manda o pacote por conta propria (~60Hz)
		if now - (spoof.seen or 0) > 0.25 and now - (spoof.lastSend or 0) >= 0.016 then
			spoof.lastSend = now
			spoof.selfSend = true
			pcall(function() spoof.remote:FireServer(char, b) end)
			spoof.selfSend = false
		end
	end

	local function step()
		if G14.dead then return end
		pcall(espFrame)
		pcall(reachStep)
		G14.reachActive = spoof.active
		local now = os.clock()
		if now - G14.lastScan < 0.2 then return end
		G14.lastScan = now
		local ok, err = pcall(refresh)
		if ok then
			G14.note = ""
		else
			G14.note = tostring(err)
		end
	end

	function G14.onFrame()
		step()
	end

	function G14.shutdown()
		G14.dead = true
		for part, e in pairs(G14.entries) do
			restoreEntry(part, e)
			G14.entries[part] = nil
		end
		for char, rec in pairs(G14.watched) do
			if rec.conn ~= nil then pcall(function() rec.conn:Disconnect() end) end
			G14.watched[char] = nil
		end
		for plr in pairs(G14.esp) do
			pcall(destroyEspObj, plr)
		end
		G14.espCount = 0
		spoof.active = false
		spoof.target = nil
		G14.reachActive = false
		if hookInstalled and hookOldName ~= nil then
			pcall(hookmetamethod, game, "__namecall", hookOldName)
			hookInstalled = false
		end
		for i = 1, #G14.conns do
			pcall(function() G14.conns[i]:Disconnect() end)
		end
		G14.conns = {}
		G14.tracked = 0
	end

	-- character entrou/saiu: forca refresh no proximo frame / restaura
	local okC1, c1 = pcall(function()
		return Workspace.Characters.ChildAdded:Connect(function() G14.lastScan = -10 end)
	end)
	if okC1 and c1 then G14.conns[#G14.conns + 1] = c1 end
	local okC2, c2 = pcall(function()
		return Workspace.Characters.ChildRemoved:Connect(function(m) pcall(restoreChar, m) end)
	end)
	if okC2 and c2 then G14.conns[#G14.conns + 1] = c2 end
	local okC3, c3 = pcall(function()
		return Players.PlayerRemoving:Connect(function(plr) pcall(destroyEspObj, plr) end)
	end)
	if okC3 and c3 then G14.conns[#G14.conns + 1] = c3 end
end)()

--══════════════════════════════════════════════════════════════════════
-- JOGO 15 (placeId 90239676899561): futebol 1v1 — auto chute com curva e
--   forca maximas, auto defesa do goleiro, ESP da trajetoria da bola e
--   auto curva no chute manual.
--   Logica igual ao KeeperDuel_RS.lua v11 (que funciona no jogo): o estado
--   vem do Controller Match do proprio jogo (TurnBegan/Resolved/WindowOpened,
--   isReady/flight/shotFrames/inMatch/spot) e os pacotes usam os modulos
--   Shared.Physics (KickTypes, KeeperDrag, Pitch, Track), Shared.Input.Swipe,
--   Shared.Config.Ball/Keeper e Shared.Net.Remotes (ShotRequest, DiveRequest,
--   KeeperAim).
--   Chute: Swipe.synthesize(target, curl, power, {mode,aspect,spot,lens}) ->
--     encodeShot -> ShotRequest. Alvo: canto alternado com margem do poste,
--     altura 0.25..0.55, curva e forca 1.0.
--   Defesa: WindowOpened abre a janela; todo tick tenta Match.flight() ate
--     ter crossing/tCross/kickAt -> tk = tCross - (agora - kickAt) ->
--     encodeDive -> DiveRequest. KeeperAim continuo (~60Hz) com rampa local
--     (KeeperDrag.absoluteTarget/encodeSample).
--   ESP: Match.shotFrames() + Track.duration/sample + Pitch.toWorld em
--     ScreenGui proprio (DisplayOrder 999, sem Drawing/toDraw -> nao desloca
--     com o cutout), linha grossa e bolinha no fim da trajetoria.
--   Auto curva: hookfunction/replaceclosure no ShotRequest.FireServer; todo
--     chute MANUAL e re-sintetizado com pickShotTarget (curva/forca max).
--══════════════════════════════════════════════════════════════════════
;(function()
	if not NYX_IS_G15 then return end

	local G15 = {
		dead = false,
		conns = {},
		turnId = nil,
		role = nil,
		spot = nil,
		resolved = false,
		lastShotTurn = nil,
		lastDiveTurn = nil,
		pendingDiveTurn = nil,
		lastShotSide = nil,
		keeperAimLast = 0,
		keeperTurnBase = nil,
		keeperSentX = 0,
		keeperSentY = nil,
		note = "",
		nShots = 0,
		nDives = 0,
		espgui = nil,
		trajFrames = {},
		ballDot = nil,
		hookOn = false,
	}
	_G.__NyxG15 = G15

	local function fixCfg()
		local c = Config.G15Shot
		if type(c) ~= "table" then c = {}; Config.G15Shot = c end
		if type(c.Enabled) ~= "boolean" then c.Enabled = false end
		if type(c.AutoCurve) ~= "boolean" then c.AutoCurve = true end
		if type(c.CurveAmount) ~= "number" then c.CurveAmount = 100 end
		if type(c.Power) ~= "number" then c.Power = 100 end
		local d = Config.G15Defense
		if type(d) ~= "table" then d = {}; Config.G15Defense = d end
		if type(d.Enabled) ~= "boolean" then d.Enabled = false end
		local t = Config.G15Traj
		if type(t) ~= "table" then t = {}; Config.G15Traj = t end
		if type(t.Enabled) ~= "boolean" then t.Enabled = false end
	end
	fixCfg()

	-- parametros fixos do script v11 (potencia/curva maximas que o motor aceita)
	local SHOT_POWER = 1.0
	local SHOT_CURVE = 1.0
	local SHOT_H_MIN = 0.25
	local SHOT_H_MAX = 0.55
	local POST_MARGIN = 0.45
	local KEEPER_HZ = 60

	-- ── modulos do jogo ──
	local RS = game:GetService("ReplicatedStorage")
	local Shared = RS:WaitForChild("Shared", 20)
	if not Shared then return end
	local PhyM = Shared:WaitForChild("Physics", 10)
	local InpM = Shared:WaitForChild("Input", 10)
	local CfgM = Shared:WaitForChild("Config", 10)
	local NetM = Shared:WaitForChild("Net", 10)
	local PS = LocalPlayer:WaitForChild("PlayerScripts", 20)
	local CtrlM = PS and PS:WaitForChild("Controllers", 10)
	if not (PhyM and InpM and CfgM and NetM and CtrlM) then return end
	local okReq, KickTypes, KeeperDrag, Pitch, Track, Swipe, CfgBall, CfgKeeper, Remotes, Match = pcall(function()
		return require(PhyM:WaitForChild("KickTypes", 10)),
			require(PhyM:WaitForChild("KeeperDrag", 10)),
			require(PhyM:WaitForChild("Pitch", 10)),
			require(PhyM:WaitForChild("Track", 10)),
			require(InpM:WaitForChild("Swipe", 10)),
			require(CfgM:WaitForChild("Ball", 10)),
			require(CfgM:WaitForChild("Keeper", 10)),
			require(NetM:WaitForChild("Remotes", 10)),
			require(CtrlM:WaitForChild("Match", 10))
	end)
	if not (okReq and type(KickTypes) == "table" and type(KeeperDrag) == "table" and type(Pitch) == "table"
		and type(Track) == "table" and type(Swipe) == "table" and type(CfgBall) == "table"
		and type(CfgKeeper) == "table" and type(Remotes) == "table" and type(Match) == "table") then
		warn("[Nyx] G15: modulos do futebol nao carregaram: " .. tostring(KickTypes))
		return
	end
	local okRem, remShot, remDive, remAim = pcall(function()
		local function get(n)
			if type(Remotes.get) == "function" then
				local ok, r = pcall(Remotes.get, n)
				if ok and r then return r end
			end
			return Remotes[n]
		end
		return get("ShotRequest"), get("DiveRequest"), get("KeeperAim")
	end)
	if not (okRem and remShot and remDive and remAim) then
		warn("[Nyx] G15: remotes do futebol nao encontrados")
		return
	end

	local rng = Random.new()

	local function setNote(s)
		G15.note = s
	end

	--───────────────────────── EVENTOS DO JOGO ──────────────────────────
	local function onTurn(turnId, role, spot)
		G15.turnId = turnId
		G15.role = role
		G15.spot = spot
		G15.resolved = false
		G15.lastShotTurn = nil
		G15.pendingDiveTurn = nil
		G15.keeperSentX, G15.keeperSentY = 0, nil
		setNote(string.format("turno %s (%s)", tostring(turnId), tostring(role)))
	end

	local function onResolved(_header)
		G15.resolved = true
		G15.pendingDiveTurn = nil
	end

	--───────────────────────── AUTO CHUTE ──────────────────────────────
	local function viewportModeAspect()
		local cam = Workspace.CurrentCamera
		local vp = (cam and cam.ViewportSize) or Vector2.new(1080, 1920)
		local w, h = vp.X, vp.Y
		if w < 2 or h < 2 then w, h = 1080, 1920 end
		local aspect = w / math.max(h, 1)
		local mode = (aspect < 1) and KickTypes.Modes.portrait or KickTypes.Modes.landscape
		return mode, aspect
	end

	local function currentLens()
		local cam = Workspace.CurrentCamera
		return cam and cam.FieldOfView or nil
	end

	local function pickShotTarget()
		local goal = Pitch.Goal
		local maxX = goal.HalfWidth - POST_MARGIN
		local side
		if G15.lastShotSide ~= nil then
			side = -G15.lastShotSide
		else
			side = (rng:NextNumber() < 0.5) and -1 or 1
		end
		G15.lastShotSide = side
		local x = side * (maxX * (0.80 + rng:NextNumber() * 0.20))
		local y = SHOT_H_MIN + rng:NextNumber() * (SHOT_H_MAX - SHOT_H_MIN)
		-- curva sempre no maximo, do lado do alvo (igual ao v11)
		local curl = side * math.clamp(SHOT_CURVE, -1, 1)
		return Vector3.new(x, y, 0), curl, math.clamp(SHOT_POWER, 0, 1)
	end

	local function doAutoShot()
		local okR, ready = pcall(Match.isReady)
		if not (okR and ready) then return end
		local turnId = G15.turnId
		if turnId == nil or turnId == G15.lastShotTurn then return end

		local mode, aspect = viewportModeAspect()
		local target, curl, power = pickShotTarget()
		local okSp, spot = pcall(function() return G15.spot or Match.spot() end)
		if not okSp then spot = G15.spot end
		local okSynth, swipe = pcall(Swipe.synthesize, target, curl, power, {
			mode   = mode,
			aspect = aspect,
			spot   = spot,
			lens   = currentLens(),
		})
		if not okSynth or swipe == nil or swipe.points == nil then
			setNote("chute: synthesize falhou")
			return
		end
		local payload = {
			kind      = KickTypes.Kinds.match,
			turnId    = turnId,
			releaseAt = Workspace:GetServerTimeNow(),
			aspect    = aspect,
			mode      = mode,
			flags     = 0,
			durMs     = swipe.durMs,
			points    = swipe.points,
		}
		local okEnc, buf = pcall(KickTypes.encodeShot, payload)
		if not okEnc or buf == nil then
			setNote("chute: encodeShot falhou")
			return
		end
		G15.lastShotTurn = turnId
		-- marca o chute automatico pro hook nao re-sintetizar de novo (senao
		-- pickShotTarget roda 2x por chute e o lado alternado nao alterna)
		G15.inAutoShot = true
		local okF = pcall(function() remShot:FireServer(buf) end)
		G15.inAutoShot = false
		if okF then
			G15.nShots = G15.nShots + 1
			setNote(string.format("chute turno %s (pwr %.0f%% curva %.0f%%)", tostring(turnId), power * 100, curl * 100))
		else
			setNote("chute: FireServer falhou")
		end
	end

	--───────────────────────── AUTO DEFESA ─────────────────────────────
	local function classify(px, py, x0)
		local c = CfgKeeper.Classify
		if py < c.LowY then return "low" end
		if py <= c.HighY then return "mid" end
		return (math.abs(px - (x0 or 0)) < c.JumpX) and "jump" or "high"
	end

	local function sendKeeperAim(turnId, px, py)
		local now = os.clock()
		if now - G15.keeperAimLast < (1 / KEEPER_HZ) - 0.002 then return end
		local dt = (G15.keeperAimLast == 0) and (1 / KEEPER_HZ) or (now - G15.keeperAimLast)
		G15.keeperAimLast = now

		if G15.keeperTurnBase == nil or G15.keeperTurnBase.turnId ~= turnId then
			G15.keeperTurnBase = { turnId = turnId, t0 = Workspace:GetServerTimeNow() }
		end
		local t = Workspace:GetServerTimeNow() - G15.keeperTurnBase.t0

		-- rampa: avanca no maximo SpeedX/SpeedY*dt por chamada em direcao ao
		-- alvo real; o alvo final continua sendo o crossing de verdade
		if G15.keeperSentY == nil then
			G15.keeperSentX, G15.keeperSentY = px, CfgKeeper.Drag.StartY
		end
		local maxStepX = CfgKeeper.Drag.SpeedX * dt
		local maxStepY = CfgKeeper.Drag.SpeedY * dt
		G15.keeperSentX = G15.keeperSentX + math.clamp(px - G15.keeperSentX, -maxStepX, maxStepX)
		G15.keeperSentY = G15.keeperSentY + math.clamp(py - G15.keeperSentY, -maxStepY, maxStepY)

		local cx, cy = KeeperDrag.absoluteTarget(G15.keeperSentX, G15.keeperSentY)
		local okEnc, buf = pcall(KeeperDrag.encodeSample, {
			kind   = KickTypes.Kinds.match,
			turnId = turnId,
			t      = t,
			x      = cx,
			y      = cy,
		})
		if okEnc and buf ~= nil then
			pcall(function() remAim:FireServer(buf) end)
		end
	end

	local function fireDive(turnId, px, py, tk)
		local lim = KickTypes.DiveLimits
		px = math.clamp(px, -lim.XMax, lim.XMax)
		py = math.clamp(py, lim.YMin, lim.YMax)
		tk = math.clamp(tk, lim.TkMin, lim.TkMax)

		local flight = Match.flight()
		local x0 = flight and flight.x0 or 0
		local diveKind = classify(px, py, x0)

		local okEnc, buf = pcall(KickTypes.encodeDive, {
			kind     = KickTypes.Kinds.match,
			turnId   = turnId,
			tk       = tk,
			px       = px,
			py       = py,
			diveKind = diveKind,
		})
		if okEnc and buf ~= nil then
			local okF = pcall(function() remDive:FireServer(buf) end)
			if okF then
				G15.nDives = G15.nDives + 1
				setNote(string.format("dive turno %s tk %.3f (%.2f, %.2f) %s", tostring(turnId), tk, px, py, tostring(diveKind)))
			end
		end
	end

	-- dispara o dive de verdade; tenta tanto direto no WindowOpened (caso
	-- raro onde flight ja chegou antes) quanto no poll do tick (caso normal)
	local function tryFireDive(turnId)
		if G15.pendingDiveTurn ~= turnId then return true end
		if G15.turnId ~= turnId or G15.resolved then
			G15.pendingDiveTurn = nil
			return true
		end
		if G15.lastDiveTurn == turnId then
			G15.pendingDiveTurn = nil
			return true
		end

		local flight = Match.flight()
		if flight == nil or flight.crossing == nil or flight.tCross == nil or flight.kickAt == nil then
			return false -- ainda nao chegou, continua tentando no proximo frame
		end
		local crossing = flight.crossing

		G15.lastDiveTurn = turnId
		G15.pendingDiveTurn = nil
		local now = Workspace:GetServerTimeNow()
		local tk = flight.tCross - (now - flight.kickAt)
		fireDive(turnId, crossing.x, crossing.y, tk)
		return true
	end

	-- WindowOpened so ABRE a janela: o disparo acontece aqui ou no poll do
	-- tick, o que vier primeiro (WindowOpened e o pacote do flight sao
	-- envios de rede separados, sem ordem garantida)
	local function onWindowOpened(turnId)
		if not (Config.G15Defense and Config.G15Defense.Enabled == true) then return end
		if G15.turnId ~= turnId or G15.resolved then return end
		if G15.lastDiveTurn == turnId then return end
		G15.pendingDiveTurn = turnId
		setNote("janela aberta turno " .. tostring(turnId))
		tryFireDive(turnId)
	end

	local function pollDiveReady()
		if G15.pendingDiveTurn == nil then return end
		tryFireDive(G15.pendingDiveTurn)
	end

	local function doAutoDefense()
		local turnId = G15.turnId
		if turnId == nil then return end
		if G15.resolved then return end

		local flight = Match.flight()
		if flight == nil then
			local home = Pitch.keeperHome(G15.spot or Match.spot())
			sendKeeperAim(turnId, home, CfgKeeper.Drag.StartY)
			return
		end

		local crossing = flight.crossing
		if crossing ~= nil then
			sendKeeperAim(turnId, crossing.x, crossing.y)
		end

		pollDiveReady()
	end

	--───────────────────────── ESP: TRAJETORIA ─────────────────────────
	local TRAJ_SEGMENTS = 24
	local TRAJ_COLOR = Color3.fromRGB(255, 45, 210) -- magenta forte
	local BALL_COLOR = Color3.fromRGB(255, 245, 60) -- amarelo
	local TRAJ_THICK = 4

	local function buildEsp()
		if G15.espgui ~= nil then return end
		local gui = Instance.new("ScreenGui")
		gui.Name = "NyxG15_ESP"
		gui.ResetOnSpawn = false
		gui.IgnoreGuiInset = true
		pcall(function() gui.DisplayOrder = 999 end)
		pcall(function() gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling end)
		local ok, h = pcall(function() return gethui and gethui() end)
		if ok and h then
			local okP = pcall(function() gui.Parent = h end)
			if not okP then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end
		else
			local okC, cg = pcall(function() return game:GetService("CoreGui") end)
			if okC and cg then
				local okP = pcall(function() gui.Parent = cg end)
				if not okP then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end
			else
				gui.Parent = LocalPlayer:WaitForChild("PlayerGui")
			end
		end
		G15.espgui = gui
		G15.trajFrames = {}
		for i = 1, TRAJ_SEGMENTS do
			local seg = Instance.new("Frame")
			seg.Name = "Seg" .. i
			seg.BorderSizePixel = 0
			seg.BackgroundColor3 = TRAJ_COLOR
			seg.AnchorPoint = Vector2.new(0.5, 0.5)
			seg.Visible = false
			seg.Parent = gui
			G15.trajFrames[i] = seg
		end
		local dot = Instance.new("Frame")
		dot.Name = "BallDot"
		dot.Size = UDim2.fromOffset(20, 20)
		dot.AnchorPoint = Vector2.new(0.5, 0.5)
		dot.BackgroundColor3 = BALL_COLOR
		dot.BorderSizePixel = 0
		dot.Visible = false
		dot.Parent = gui
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = dot
		G15.ballDot = dot
	end

	local function hideTraj()
		if G15.espgui == nil then return end
		for _, f in ipairs(G15.trajFrames) do
			if f ~= nil then f.Visible = false end
		end
		if G15.ballDot ~= nil then G15.ballDot.Visible = false end
	end

	local function drawSegment(frame, a, b)
		if a == nil or b == nil then
			frame.Visible = false
			return
		end
		local mid = (a + b) / 2
		local delta = b - a
		local len = delta.Magnitude
		if len < 0.5 then
			frame.Visible = false
			return
		end
		frame.Visible = true
		frame.Size = UDim2.fromOffset(math.max(len, 1), TRAJ_THICK)
		frame.Position = UDim2.fromOffset(mid.X, mid.Y)
		frame.Rotation = math.deg(math.atan2(delta.Y, delta.X))
	end

	local function updateTrajectory()
		if G15.espgui == nil then buildEsp() end
		if G15.espgui == nil then return end
		if not (Config.G15Traj and Config.G15Traj.Enabled == true) then
			hideTraj()
			return
		end
		local frames = Match.shotFrames()
		if frames == nil or #frames < 2 then
			hideTraj()
			return
		end
		local hz = CfgBall.TrackHz
		local dur = Track.duration(frames, hz)
		if dur <= 0 then
			hideTraj()
			return
		end
		local cam = Workspace.CurrentCamera
		if cam == nil then
			hideTraj()
			return
		end

		local prevScreen = nil
		local lastOnScreen = nil
		for i = 0, TRAJ_SEGMENTS do
			local t = (i / TRAJ_SEGMENTS) * dur
			local pos = Track.sample(frames, hz, t)
			local world = Pitch.toWorld(pos)
			local screen, onScreen = cam:WorldToViewportPoint(world)
			local flat = onScreen and Vector2.new(screen.X, screen.Y) or nil
			if i > 0 then
				drawSegment(G15.trajFrames[i], prevScreen, flat)
			end
			if flat ~= nil then
				lastOnScreen = flat
			end
			prevScreen = flat
		end

		if lastOnScreen ~= nil then
			G15.ballDot.Visible = true
			G15.ballDot.Position = UDim2.fromOffset(lastOnScreen.X, lastOnScreen.Y)
		elseif G15.ballDot ~= nil then
			G15.ballDot.Visible = false
		end
	end

	--───────────────────────── AUTO CURVA (manual) ─────────────────────
	-- hook no ShotRequest.FireServer: todo chute MANUAL e decodificado,
	-- re-sintetizado com pickShotTarget (curva e forca maximas) e re-encodado
	local hasHookSupport = (typeof(hookfunction) == "function") or (typeof(replaceclosure) == "function")
	local originalFireServer
	local hookedFireServer

	hookedFireServer = function(self, buf, ...)
		if G15.inAutoShot or self ~= remShot or not (Config.G15Shot and Config.G15Shot.AutoCurve == true) then
			return originalFireServer(self, buf, ...)
		end
		local okDec, payload = pcall(KickTypes.decodeShot, buf)
		if not okDec or type(payload) ~= "table" then
			return originalFireServer(self, buf, ...)
		end
		local target, curl, power = pickShotTarget()
		local okSp, spot = pcall(function() return G15.spot or Match.spot() end)
		if not okSp then spot = G15.spot end
		local okSynth, swipe = pcall(Swipe.synthesize, target, curl, power, {
			mode   = payload.mode,
			aspect = payload.aspect,
			spot   = spot,
			lens   = currentLens(),
		})
		if not okSynth or swipe == nil or swipe.points == nil then
			return originalFireServer(self, buf, ...)
		end
		payload.points = swipe.points
		payload.durMs  = swipe.durMs
		local okEnc, newBuf = pcall(KickTypes.encodeShot, payload)
		if not okEnc or newBuf == nil then
			return originalFireServer(self, buf, ...)
		end
		setNote(string.format("auto curva no chute manual (curva %.0f%% pwr %.0f%%)", curl * 100, power * 100))
		return originalFireServer(self, newBuf, ...)
	end

	local function installAutoCurveHook()
		if not hasHookSupport then return end
		local okO, orig = pcall(function() return remShot.FireServer end)
		if not okO or orig == nil then return end
		originalFireServer = orig
		-- hookfunction(orig, hook) troca o codigo do orig e devolve a copia
		-- restaurada (o original de verdade): guarda ela no upvalue pra o
		-- hook chamar originalFireServer sem recursar
		if typeof(hookfunction) == "function" then
			local okH, restored = pcall(hookfunction, orig, hookedFireServer)
			if okH then
				if type(restored) == "function" then originalFireServer = restored end
				G15.hookOn = true
			end
		elseif typeof(replaceclosure) == "function" then
			local okH, restored = pcall(replaceclosure, orig, hookedFireServer)
			if okH then
				if type(restored) == "function" then originalFireServer = restored end
				G15.hookOn = true
			end
		end
	end

	--───────────────────────── LOOP ────────────────────────────────────
	function G15.onFrame()
		if G15.dead then return end
		local okM, inMatch = pcall(Match.inMatch)
		if not (okM and inMatch) then
			hideTraj()
			return
		end
		local ok, err = pcall(function()
			if Config.G15Shot and Config.G15Shot.Enabled == true then doAutoShot() end
			if Config.G15Defense and Config.G15Defense.Enabled == true then doAutoDefense() end
		end)
		if not ok then setNote("erro no loop: " .. tostring(err)) end
		local okT = pcall(updateTrajectory)
		if not okT then hideTraj() end
	end

	function G15.shutdown()
		G15.dead = true
		for i = 1, #G15.conns do
			pcall(function() G15.conns[i]:Disconnect() end)
		end
		G15.conns = {}
		if G15.espgui ~= nil then
			pcall(function() G15.espgui:Destroy() end)
		end
		G15.espgui = nil
		G15.trajFrames = {}
		G15.ballDot = nil
		if G15.hookOn and originalFireServer ~= nil then
			pcall(function()
				if typeof(hookfunction) == "function" then
					hookfunction(remShot.FireServer, originalFireServer)
				else
					replaceclosure(remShot.FireServer, originalFireServer)
				end
			end)
			G15.hookOn = false
		end
		G15.turnId = nil
		G15.spot = nil
		G15.pendingDiveTurn = nil
	end

	--───────────────────────── BOOT ────────────────────────────────────
	buildEsp()
	local function addConn(sig, fn)
		if sig == nil then return end
		local ok, c = pcall(function() return sig:Connect(fn) end)
		if ok and c then G15.conns[#G15.conns + 1] = c end
	end
	addConn(Match.TurnBegan, function(turnId, role, spot)
		local ok, err = pcall(onTurn, turnId, role, spot)
		if not ok then setNote("turno: erro") end
	end)
	addConn(Match.Resolved, function(header)
		local ok, err = pcall(onResolved, header)
		if not ok then G15.resolved = true end
	end)
	addConn(Match.WindowOpened, function(turnId)
		local ok, err = pcall(onWindowOpened, turnId)
		if not ok then setNote("janela: erro") end
	end)
	installAutoCurveHook()
end)()

--══════════════════════════════════════════════════════════════════════
-- JOGO 16 (placeId 136372246050123, STICK BATTLES): auto kill, auto eat
--   (EatHeads) e hitbox expander (reach no golpe).
--   Dump (placeVersion 1007) / Knit: o cliente do jogo so conversa com o
--   WeaponManager do server por RF.UseAbility / RF.EatHeads (sem args; a
--   tecla E e o botao EatHeads chamam EatHeads()) e escuta RE.ToolActivated
--   (args: duracao, "ToolHit"/"Ability") / RE.PlayerKilled /
--   RE.EffectReplicator. Nao existe remote de hit no cliente: o ataque e o
--   proprio Tool do jogo (tag "Weapon", tag "HasAbility"); clicar ativa o
--   Tool.Activated, que o engine replica pro server (o server valida o
--   acerto pelo contato/direcao do stick).
--   Auto kill: pega o Tool com tag Weapon (equipado ou no Backpack e
--     equips com Humanoid:EquipTool), escolhe o player vivo mais perto
--     (ignora Invicible e morto), encara o alvo (HumanoidRootPart.CFrame
--     lookAt, replica), segue com Humanoid:MoveTo e chama tool:Activate()
--     no intervalo (respeita tool.Enabled, CanAttack e o cooldown que o
--     server manda em RE.ToolActivated).
--   Auto eat: invoca RF.EatHeads no intervalo em task.spawn com lock.
--   Hitbox expander especifico: o acerto e do server pelo contato do
--     stick/corpo, entao o expander e o reach: no golpe do auto kill, com
--     alvo entre ~3 e Hit.Reach studs, o personagem e posicionado encostado
--     no alvo (2.2 studs, encarando) antes do tool:Activate() — o alcance
--     efetivo do stab vira o slider.
--   Sem aim/ESP generico do hub (onFrame retorna cedo pro G16).
--══════════════════════════════════════════════════════════════════════
;(function()
	if not NYX_IS_G16 then return end

	local G16 = {
		dead = false,
		conns = {},
		target = nil,
		note = "",
		nAtk = 0,
		nEat = 0,
		nReach = 0,
		cd = nil,
		lastAtk = 0,
		lastMove = 0,
		eatBusy = false,
		eatStarted = 0,
		lastEatTry = 0,
		rfEat = nil,
		reTool = nil,
		wm = nil,
	}
	_G.__NyxG16 = G16

	local function fixCfg()
		local k = Config.G16Kill
		if type(k) ~= "table" then k = {}; Config.G16Kill = k end
		if type(k.Enabled) ~= "boolean" then k.Enabled = false end
		if type(k.Range) ~= "number" then k.Range = 60 end
		if type(k.Delay) ~= "number" then k.Delay = 0.2 end
		if type(k.Chase) ~= "boolean" then k.Chase = true end
		if type(k.Face) ~= "boolean" then k.Face = true end
		local e = Config.G16Eat
		if type(e) ~= "table" then e = {}; Config.G16Eat = e end
		if type(e.Enabled) ~= "boolean" then e.Enabled = false end
		if type(e.Delay) ~= "number" then e.Delay = 0.5 end
		local h = Config.G16Hit
		if type(h) ~= "table" then h = {}; Config.G16Hit = h end
		if type(h.Enabled) ~= "boolean" then h.Enabled = false end
		if type(h.Reach) ~= "number" then h.Reach = 14 end
	end
	fixCfg()

	local RS = game:GetService("ReplicatedStorage")

	-- ── remotes do WeaponManager (Knit) ──
	local function findKnitWmFolder()
		local lib = RS:FindFirstChild("Library")
		if lib == nil then return nil end
		local knit = lib:FindFirstChild("Knit")
		if knit == nil then return nil end
		local inner = knit:FindFirstChild("Knit")
		local holder = inner or knit
		local services = holder:FindFirstChild("Services") or knit:FindFirstChild("Services")
		if services == nil then return nil end
		return services:FindFirstChild("WeaponManager")
	end

	local function resolveRemotes()
		if G16.rfEat ~= nil then return true end
		local wm = findKnitWmFolder()
		if wm == nil then return false end
		local rf = wm:FindFirstChild("RF")
		local re = wm:FindFirstChild("RE")
		if rf == nil then return false end
		local eat = rf:FindFirstChild("EatHeads")
		if eat == nil then return false end
		G16.rfEat = eat
		G16.reTool = (re ~= nil) and re:FindFirstChild("ToolActivated") or nil
		if G16.reTool ~= nil and G16.toolConn == nil then
			local ok, c = pcall(function()
				return G16.reTool.OnClientEvent:Connect(function(a1, a2)
					if a2 == "ToolHit" and type(a1) == "number" then
						G16.cd = a1
					end
				end)
			end)
			if ok and c then
				G16.toolConn = c
				G16.conns[#G16.conns + 1] = c
			end
		end
		return true
	end
	resolveRemotes()

	local function getKnitWm()
		if G16.wm ~= nil then return G16.wm end
		local ok, lib = pcall(function() return require(RS:WaitForChild("Library", 5)) end)
		if ok and type(lib) == "table" and type(lib.Knit) == "table" then
			local ok2, wm = pcall(function() return lib.Knit:GetService("WeaponManager") end)
			if ok2 and type(wm) == "table" and type(wm.EatHeads) == "function" then
				G16.wm = wm
				return wm
			end
		end
		return nil
	end

	-- ── personagem / alvo ──
	local function charOf(plr)
		local ok, ch = pcall(function() return plr.Character end)
		if ok then return ch end
		return nil
	end

	local function aliveHum(char)
		if char == nil then return nil end
		local hum = char:FindFirstChildOfClass("Humanoid")
		if hum == nil or hum.Health <= 0 then return nil end
		return hum
	end

	local function rootOf(char)
		if char == nil then return nil end
		return char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Torso")
	end

	local function isWeapon(t)
		local ok, tag = pcall(function() return t:HasTag("Weapon") end)
		return ok and tag
	end

	local function equippedWeapon(char)
		if char == nil then return nil end
		local ok, list = pcall(function() return char:GetChildren() end)
		if not ok then return nil end
		for i = 1, #list do
			local t = list[i]
			if t:IsA("Tool") and isWeapon(t) then return t end
		end
		return nil
	end

	local function ensureWeapon(char, hum)
		local t = equippedWeapon(char)
		if t ~= nil then return t end
		local bp = LocalPlayer:FindFirstChildOfClass("Backpack")
		if bp == nil then return nil end
		local pick = nil
		local fallback = nil
		local ok, list = pcall(function() return bp:GetChildren() end)
		if ok then
			for i = 1, #list do
				local c = list[i]
				if c:IsA("Tool") then
					if isWeapon(c) then
						pick = c
						break
					end
					if fallback == nil then fallback = c end
				end
			end
		end
		if pick == nil then pick = fallback end
		if pick == nil then return nil end
		pcall(function() hum:EquipTool(pick) end)
		return equippedWeapon(char) or pick
	end

	local function findTarget(myRoot, range)
		local myPos = myRoot.Position
		local best, bestD = nil, range
		local okL, players = pcall(function() return Players:GetPlayers() end)
		if not okL then return nil end
		for i = 1, #players do
			local plr = players[i]
			if plr ~= LocalPlayer then
				local ch = charOf(plr)
				local hum = aliveHum(ch)
				local root = rootOf(ch)
				if hum ~= nil and root ~= nil then
					local okInv, inv = pcall(function() return ch:GetAttribute("Invicible") end)
					if not (okInv and inv == true) then
						local d = (root.Position - myPos).Magnitude
						if d <= bestD then
							bestD = d
							best = { plr = plr, char = ch, hum = hum, root = root, dist = d }
						end
					end
				end
			end
		end
		return best
	end

	local function facePoint(myRoot, pos)
		local p = myRoot.Position
		local flat = Vector3.new(pos.X, p.Y, pos.Z)
		if (flat - p).Magnitude < 0.05 then return false end
		myRoot.CFrame = CFrame.lookAt(p, flat)
		return true
	end

	-- reach no golpe: encosta o personagem no alvo antes do Activate
	local function reachTo(myRoot, tgtRoot, reach)
		local p = myRoot.Position
		local tp = tgtRoot.Position
		local flat = Vector3.new(tp.X - p.X, 0, tp.Z - p.Z)
		local d = flat.Magnitude
		if d <= 3.2 or d > reach then return false end
		local dir = flat / d
		local dest = Vector3.new(tp.X - dir.X * 2.2, p.Y, tp.Z - dir.Z * 2.2)
		myRoot.CFrame = CFrame.lookAt(dest, Vector3.new(tp.X, p.Y, tp.Z))
		return true
	end

	-- ── auto kill ──
	local function stepKill(now)
		local cfgK = Config.G16Kill
		if cfgK == nil or cfgK.Enabled ~= true then
			G16.target = nil
			return
		end
		local ch = charOf(LocalPlayer)
		local hum = aliveHum(ch)
		local myRoot = rootOf(ch)
		if hum == nil or myRoot == nil then
			G16.target = nil
			return
		end

		local range = math.clamp(tonumber(cfgK.Range) or 60, 3, 300)
		local tgt = findTarget(myRoot, range)
		G16.target = tgt
		if tgt == nil then return end

		local tool = ensureWeapon(ch, hum)
		if tool == nil then
			G16.note = "sem stick (Tool) no character/Backpack"
			return
		end

		local myPos = myRoot.Position
		local tp = tgt.root.Position
		local flat = Vector3.new(tp.X - myPos.X, 0, tp.Z - myPos.Z)
		local dist = flat.Magnitude

		-- segue o alvo
		if cfgK.Chase ~= false and dist > 4.5 and now - G16.lastMove >= 0.1 then
			G16.lastMove = now
			pcall(function() hum:MoveTo(tp) end)
		end

		-- encara o alvo
		if cfgK.Face ~= false and dist > 0.05 then
			facePoint(myRoot, tp)
		end

		-- ataca no ritmo (tool.Enabled false / CanAttack false = cooldown do jogo)
		local okCA, canAttack = pcall(function() return ch:GetAttribute("CanAttack") end)
		if okCA and canAttack == false then return end
		if tool.Enabled == false then return end
		local wait = math.max(tonumber(cfgK.Delay) or 0.2, tonumber(G16.cd) or 0)
		if now - G16.lastAtk < wait then return end
		G16.lastAtk = now

		-- hitbox expander (reach): encosta antes de ativar
		if Config.G16Hit ~= nil and Config.G16Hit.Enabled == true then
			local reach = math.clamp(tonumber(Config.G16Hit.Reach) or 14, 3, 40)
			local okW, warped = pcall(reachTo, myRoot, tgt.root, reach)
			if okW and warped then
				G16.nReach = G16.nReach + 1
				facePoint(myRoot, tgt.root.Position)
			end
		end

		local okA = pcall(function() tool:Activate() end)
		if okA then
			G16.nAtk = G16.nAtk + 1
			G16.note = string.format("alvo %s (%.0f st)", tgt.plr.Name, dist)
		else
			G16.note = "Activate falhou"
		end
	end

	-- ── auto eat (EatHeads) ──
	local function stepEat(now)
		local cfgE = Config.G16Eat
		if cfgE == nil or cfgE.Enabled ~= true then return end
		if G16.eatBusy then
			if now - G16.eatStarted < 2.5 then return end
			G16.eatBusy = false
		end
		local interval = math.clamp(tonumber(cfgE.Delay) or 0.5, 0.05, 5)
		if now - G16.lastEatTry < interval then return end
		G16.lastEatTry = now

		local rf = G16.rfEat
		if rf == nil then
			if not resolveRemotes() then
				G16.note = "EatHeads: remote nao encontrado"
				return
			end
			rf = G16.rfEat
		end
		if rf == nil then return end

		G16.eatBusy = true
		G16.eatStarted = now
		task.spawn(function()
			local ok, res = pcall(function() return rf:InvokeServer() end)
			G16.eatBusy = false
			if ok then
				G16.nEat = G16.nEat + 1
				G16.note = string.format("EatHeads chamado #%d (%s)", G16.nEat, tostring(res))
			else
				G16.note = "EatHeads: erro no InvokeServer"
			end
		end)
	end

	function G16.onFrame()
		if G16.dead then return end
		local now = os.clock()
		local ok1 = pcall(stepKill, now)
		if not ok1 then G16.note = "auto kill: erro" end
		local ok2 = pcall(stepEat, now)
		if not ok2 then G16.note = "auto eat: erro" end
	end

	function G16.shutdown()
		G16.dead = true
		for i = 1, #G16.conns do
			pcall(function() G16.conns[i]:Disconnect() end)
		end
		G16.conns = {}
		G16.toolConn = nil
		G16.target = nil
		G16.rfEat = nil
		G16.reTool = nil
		G16.wm = nil
		G16.eatBusy = false
	end
end)()

local function onFrame()
	if NYX_IS_G16 then
		-- jogo 16 (Stick Battles): auto kill/auto eat/hitbox rodam no tick do _G.__NyxG16
		local g16 = rawget(_G, "__NyxG16")
		if g16 then pcall(g16.onFrame) end
		return
	end
	if NYX_IS_G15 then
		-- jogo 15: auto chute/defesa e ESP da trajetoria rodam no tick do _G.__NyxG15
		local g15 = rawget(_G, "__NyxG15")
		if g15 then pcall(g15.onFrame) end
		return
	end
	if NYX_IS_G14 then
		-- jogo 14: hitbox expander + ESP de inimigos rodam no tick do _G.__NyxG14
		pcall(detectDrawOffset)
		local g14 = rawget(_G, "__NyxG14")
		if g14 then pcall(g14.onFrame) end
		return
	end
	if NYX_IS_G13 then
		-- jogo 13: auto chute/defesa e ESP da bola rodam no tick do _G.__NyxG13
		local g13 = rawget(_G, "__NyxG13")
		if g13 then pcall(g13.onFrame) end
		return
	end
	if NYX_IS_G12 then
		-- jogo 12: a logica roda no tick do _G.__NyxG12; sem aim/ESP generico
		return
	end
	if NYX_IS_G10 then
		-- jogo 10: ESP de players + trajetória desenhada pelo G10.onFrame
		pcall(detectDrawOffset)
		pcall(updateESP)
		local g10 = rawget(_G, "__NyxG10")
		if g10 then pcall(g10.onFrame) end
		return
	end
	if NYX_IS_G11 then
		-- jogo 11: mantem a aba ESP do hub (o ESP anomalias usa o
		-- Highlight e roda no tick do G11, sem desenho aqui)
		pcall(detectDrawOffset)
		pcall(updateESP)
		return
	end
	if IS_G7 or IS_G8 or IS_G9 then
		-- jogos com UI própria: mantem a aba ESP funcionando
		pcall(detectDrawOffset)
		pcall(updateESP)
		return
	end
	if IS_G2 and g2CamHold then pcall(g2RestoreCamera) end
	if IS_G2 and g2CamHold then pcall(g2RestoreCamera) end
	if IS_G3 and g3CamHold then pcall(g3RestoreCamera) end
	if IS_G3 then
		g3UpdateHooks()
		g3UpdateHitboxes()
		if not g3SkinWrapped then pcall(g3SkinSetup) end
		if g3SkinWrapped and g3SkinVM then
			-- pcall: skin changer NUNCA pode derrubar o onFrame (aimbot/silent/ESP)
			pcall(function()
				local active = g3SkinActiveSlot()
				if active then
					local want = (Config.Skin.Enabled and Config.Skin[active]) or nil
					if g3SkinApplied[active] ~= want then
						g3SkinApplySlot(active)
					end
				end
			end)
		end
	end
	silentShotPos = nil
	detectDrawOffset()

	local center = getScreenCenter()

	if (Config.Aimbot.Enabled or Config.Silent.Enabled) and Config.Aimbot.ShowFOV then
		fovCircle.Visible  = true
		fovCircle.Position = toDraw(center)
		fovCircle.Radius   = Config.Aimbot.FOV
	else
		fovCircle.Visible = false
	end

	local target = nil
	if Config.Aimbot.Enabled or Config.Silent.Enabled then
		silentBusy = true
		pcall(refreshTools)
		local okT, t = pcall(findTarget, center)
		silentBusy = false
		target = okT and t or nil
	else
		pcall(refreshTools)
	end
	silentTarget = (Config.Silent.Enabled and target) or nil

	if Config.Aimbot.Enabled and target then
		local camPos = Camera.CFrame.Position
		local goal   = CFrame.new(camPos, target.position)
		Camera.CFrame = Camera.CFrame:Lerp(goal, Config.Aimbot.Speed)
	end

	if IS_G4 then pcall(G4.onFrame, os.clock()) end
	if IS_G6 then pcall(G6.onFrame, os.clock()) end

	-- Jogo 3: se o botao de tiro foi apertado, deixa a Camera ja mirando no
	-- alvo neste frame (antes do RenderStepped do WeaponController), assim o
	-- sample do Pov.LookUpdate e o fireGun usam o mesmo angulo. Restaura no
	-- FireWeapon (ou no inicio do proximo onFrame, se o tiro nao sair).
	if IS_G3 and g3WantFlick then
		g3WantFlick = false
		if Config.Silent.Enabled and silentTarget and not g3CamHold and not silentBusy then
			pcall(g3ApplyFlick, false)
		end
	end

	updateESP()
end

local renderConn
local bound = pcall(function()
	RunService:BindToRenderStep("NyxAimbot", Enum.RenderPriority.Camera.Value + 1, onFrame)
end)
if not bound then
	renderConn = RunService.RenderStepped:Connect(onFrame)
end

-- hook do silent aim.
--   Jogo 1: Workspace:Raycast (direction swap) + FireServer "Fire" rewrite.
--   Jogo 2: Workspace:Spherecast com CollisionGroup "ShotRaycast" (castRays
--           do Blaster) — direction swap pro hitbox do alvo; o proprio
--           castRays monta hits/humanoid + chrono sample e manda no
--           Gun_Shoot (buffer do TEvent, nao tocamos nele).
-- REGRA: 1 chamada de oldNamecall por invocacao (Delta quebra se chamar 2x)
-- e NENHUM call de metodo em Instance/Vector3 dentro do hook (so campo,
-- tabela e aritmetica).
if IS_G4 then pcall(G4.ensure) end
if IS_G6 then pcall(G6.ensure) end
if IS_G7 then pcall(G7.ensure); if Config.AutoMake.Enabled then pcall(G7.start) end end
if IS_G8 then pcall(G8.boot) end
if IS_G9 then pcall(G9.boot) end
if IS_G12 then pcall(function()
	local g = rawget(_G, "__NyxG12")
	if g and g.ensure then g.ensure() end
end) end
local hookedOk = false
if not IS_G7 and not NYX_IS_G10 and not NYX_IS_G11 and not NYX_IS_G13 and not NYX_IS_G14 and not NYX_IS_G15 and not NYX_IS_G16 and hookmetamethod and getnamecallmethod and ((IS_G2 and Workspace.Spherecast) or Workspace.Raycast or IS_G9) then
	pcall(function()
		local oldName
		oldName = hookmetamethod(game, "__namecall", function(self, ...)
			local method = getnamecallmethod()
			if IS_G12 then
				-- Jogo 12: hitbox expander (CFrame do RequestHitboxOnImpact),
				-- auto-face (SetDesiredLookDirection) e contador do ResolveImpact.
				-- Sem chamada de metodo em Instance/Vector3 aqui dentro.
				if method == "FireServer" then
					local g12 = rawget(_G, "__NyxG12")
					if g12 then
						local rem = g12.rem
						if self == rem.hitbox then
							local a1, a2, a3 = ...
							local cf = (a3 ~= nil and g12.hitCfById[a3]) or g12.hitCf
							if cf ~= nil then
								return oldName(self, cf, a2, a3)
							end
							return oldName(self, a1, a2, a3)
						elseif self == rem.look then
							local a1, a2 = ...
							local lv = g12.lookVec
							if lv ~= nil then
								return oldName(self, lv, a2)
							end
							return oldName(self, a1, a2)
						elseif self == rem.resolve then
							local a1, a2, a3, a4 = ...
							if type(a2) == "string" then
								local c = g12.cnt
								local n = c[a2]
								if n ~= nil then c[a2] = n + 1 end
								g12.lastRes = a2
							end
							return oldName(self, a1, a2, a3, a4)
						end
					end
				end
				return oldName(self, ...)
			end

			if IS_G8 then
				-- Combat(method, payload): M1 guarda Punch/Swing pro fallback
				-- do M1Hit; M1Hit ganha os alvos válidos da kill aura.
				if method == "FireServer" then
					local a1, a2 = ...
					if self == G8.remoteCombat or (G8.remoteCombat == nil and self.Name == "Combat" and self.Parent ~= nil and self.Parent.Name == "RemoteEvent") then
						if a1 == "M1Hit" and type(a2) == "table" then
							pcall(G8.augmentHit, a2)
						elseif a1 == "M1" and type(a2) == "table" then
							G8.noteM1(a2)
						end
					end
				end
				return oldName(self, ...)
			end
			if IS_G9 then
				-- DaggerThrowEvent: troca mira/claim pelo plano montado no
				-- tick (G9.makePlan). Aqui NAO pode chamar metodo em
				-- Instance/Vector3 (namecall aninhado zera o estado do
				-- namecall no Delta e o oldName seguinte quebra): so campo,
				-- tabela, aritmetica e os.clock.
				if method == "FireServer" then
					if self == G9.remoteThrow or (G9.remoteThrow == nil and self.Name == "DaggerThrowEvent" and self.Parent == ReplicatedStorage) then
						local a1, a2, a3, a4, a5, a6, a7, a8 = ...
						local now = os.clock()
						G9.lastToken = a4
						G9.lastThrowAt = now
						G9.throwN = G9.throwN + 1
						G9.tpPending = false
						local plan = G9.plan
						if plan ~= nil and (now - plan.at) <= 0.5 then
							local claim = plan.claim
							if type(a7) == "table" then
								claim.al = a7.al
								claim.fk = a7.fk
							end
							G9.lastAim = plan.target
							G9.redirN = G9.redirN + 1
							return oldName(self, a1, plan.ncf, plan.naim, a4, a5, a6, claim, a8)
						end
						return oldName(self, ...)
					elseif self == G9.remoteTp or (G9.remoteTp == nil and self.Name == "DaggerTeleportEvent" and self.Parent == ReplicatedStorage) then
						G9.tpN = G9.tpN + 1
						G9.lastTpFireAt = os.clock()
						G9.tpPending = false
						G9.stuckTarget = nil
					end
				end
				return oldName(self, ...)
			end
			if IS_G6 then
				if method == "FireServer" then
					if G6.remoteSwing ~= nil and self == G6.remoteSwing then
						-- Swing(aimPoint, swingId): kill aura reescreve o aim
						-- pro alvo mais perto e guarda o id pro HitReport extra
						local a1, a2 = ...
						if Config.WcAura.Enabled and G6.kaAimPos then
							G6.pendingSwingId = a2
							G6.reportedSwing = nil
							G6.swingN = (G6.swingN or 0) + 1
							G6.lastSwingAt = os.clock()
							G6.manualId = math.max(tonumber(G6.manualId) or 0, tonumber(a2) or 0)
							return oldName(self, G6.kaAimPos, a2)
						end
						return oldName(self, a1, a2)
					elseif G6.remoteHit ~= nil and self == G6.remoteHit then
						-- HitReport(hits, flags, swingId): anexa todos os alvos
						-- no raio da kill aura (sem duplicar)
						local a1, a2, a3 = ...
						if Config.WcAura.Enabled and type(a1) == "table" then
							pcall(G6.appendHits, a1)
						end
						G6.reportedSwing = a3
						G6.reportN = (G6.reportN or 0) + 1
						return oldName(self, a1, a2, a3)
					end
				end
				return oldName(self, ...)
			end
			if IS_G4 then
				if method == "FireServer" then
					if self == G4.remoteShoot then
						-- CombatShoot: reescreve dir com balistica pro alvo
						local a1 = ...
						if type(a1) == "table" and typeof(a1.dir) == "Vector3" then
							pcall(G4.silentModifyShoot, a1)
						end
					elseif self == G4.remoteHit then
						-- CombatShotHit: deixa passar o nosso forjado e engole
						-- o claim original (que voava na mira antiga)
						local a1 = ...
						if type(a1) == "table" and a1.seq ~= nil then
							if G4.forgedHit[a1] then
								G4.forgedHit[a1] = nil
							elseif G4.silentSeqs[a1.seq] ~= nil then
								return
							end
						end
					end
				end
				return oldName(self, ...)
			end
			if IS_G3 then
				if method == "FindFirstChild" and self == g3GunModel then
					-- fireGun: PlaySound(equippedModel, "Fire") chama
					-- equippedModel:FindFirstChild("Fire") antes de ler a Camera.
					local k = ...
					if k == "Fire" and silentAlive and not silentBusy and Config.Silent.Enabled and silentTarget then
						pcall(g3ApplyFlick, true)
					end
					return oldName(self, ...)
				elseif method == "FireServer" then
					if self == g3PovRemote then
						-- look history: reescreve os angulos dos frames perto do FireTime
						local buf, cnt = ...
						pcall(g3PatchPov, buf, cnt)
					elseif self == g3AimRemote then
						local a1, a2 = ...
						if g3ShotT > 0 and g3AimLook ~= nil and (os.clock() - g3ShotClock) <= 0.35 and typeof(a2) == "Vector3" then
							return oldName(self, a1, g3AimLook)
						end
					elseif self == g3FireRemote then
						local a1, a2, a3, a4 = ...
						g3WantFlick = false
						if typeof(a4) == "table" and typeof(a4.FireTime) == "number" then
							g3ShotT = a4.FireTime
							g3ShotClock = os.clock()
						end
						-- hitbox expander: devolve info.Size original (o server
						-- conhece o tamanho real; Size expandido = flag na hora)
						if typeof(a4) == "table" and a4.Size ~= nil then
							local org = g3HbxReal[a4.Hit]
							if org ~= nil and a4.Size ~= org then
								a4.Size = org
							end
						end
						if g3CamHold then pcall(g3RestoreCamera) end
					elseif g3CamHold then
						pcall(g3RestoreCamera)
					end
					return oldName(self, ...)
				end
				return oldName(self, ...)
			end
			if IS_G2 then
				if method == "GetAttribute" and self == g2Tool then
					-- inicio do shoot(): aponta a camera pro alvo ate o FireServer
					local k = ...
					if k == "raysPerShot" and silentAlive and not silentBusy and Config.Silent.Enabled and silentTarget then
						pcall(g2FlickCamera)
					end
				elseif method == "FireServer" and g2CamHold then
					-- v35/originCFrame ja foi capturado antes do FireServer:
					-- da pra restaurar a camera ANTES do oldName (nada de
					-- codigo depois do oldName dentro do hook)
					pcall(g2RestoreCamera)
				elseif method == "Spherecast" and self == Workspace and not g2CamHold then
					-- fallback: se o flick falhar, redireciona o castRays (pode
					-- ser rejeitado pelo server se o originCFrame nao bater)
					local o, r, d, p = ...
					local okT, ndir = pcall(tryRedirectG2, o, d, p)
					if okT and ndir then
						return oldName(self, o, r, ndir, p)
					end
				end
				return oldName(self, ...)
			end
			if method == "Raycast" and self == Workspace then
				local o, d, p = ...
				local okT, ndir = pcall(tryRedirect, self, o, d, p)
				if okT and ndir then
					return oldName(self, o, ndir, p)
				end
			elseif method == "FireServer" and silentAlive and Config.Silent.Enabled then
				-- WeaponAction(tool, "Fire", aimPos, muzzle): aimPos reescrito
				-- pro ponto do alvo (torso/cabeca + lead); range conferido com
				-- a origem real (a[4]) e o Range do tool (cache toolInfos)
				local a = table.pack(...)
				if type(a[2]) == "string" and a[2] == "Fire" and typeof(a[1]) == "Instance"
					and typeof(a[3]) == "Vector3" and typeof(a[4]) == "Vector3" then
					local tpos, tchar, slack, sprd = nil, nil, nil, 0
					if silentTarget then
						tchar = silentTarget.character
						if tchar and tchar.Parent then
							tpos = silentTarget.position
							slack = silentTarget.slack
							sprd = silentTarget.spread
						end
					end
					local fallback = false
					if not tpos and silentShotPos ~= nil and (os.clock() - silentShotAt) <= 0.5 then
						tpos = silentShotPos
						fallback = true
					end
					if tpos then
						local dx = tpos.X - a[4].X
						local dy = tpos.Y - a[4].Y
						local dz = tpos.Z - a[4].Z
						local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
						local ti = toolInfos[a[1]]
						local range = ti and ti.range or nil
						local limit = range
						if limit and slack and not fallback then
							limit = limit + slack
						end
						if limit and dist > limit then
							silentShotPos = nil
							print(string.format("[Nyx] silent skip: dist %.1f > range %.1f", dist, limit))
							return oldName(self, ...)
						end
						silentShotPos = nil
						local pname = "?"
						if silentTarget and silentTarget.partName then pname = silentTarget.partName end
						print(string.format("[Nyx] silent Fire -> %s (%.1f, %.1f, %.1f) dist=%.1f range=%s spread=%.2f",
							tostring(pname), tpos.X, tpos.Y, tpos.Z, dist, tostring(range), sprd or 0))
						return oldName(self, a[1], a[2], tpos, a[4])
					end
				end
			end
			return oldName(self, ...)
		end)
		hookRestore = function() pcall(hookmetamethod, game, "__namecall", oldName) end
		hookedOk = true
	end)
end
if not IS_G7 and not IS_G8 and not NYX_IS_G10 and not NYX_IS_G11 and not NYX_IS_G13 and not NYX_IS_G14 and not NYX_IS_G15 and not NYX_IS_G16 and not hookedOk and hookfunction and ((IS_G2 and Workspace.Spherecast) or Workspace.Raycast) then
	pcall(function()
		if IS_G9 then
			if G9.remoteThrow then
				local oldThrow
				oldThrow = hookfunction(G9.remoteThrow.FireServer, function(self, a1, a2, a3, a4, a5, a6, a7, a8)
					local now = os.clock()
					G9.lastToken = a4
					G9.lastThrowAt = now
					G9.throwN = G9.throwN + 1
					G9.tpPending = false
					local plan = G9.plan
					if plan ~= nil and (now - plan.at) <= 0.5 then
						local claim = plan.claim
						if type(a7) == "table" then
							claim.al = a7.al
							claim.fk = a7.fk
						end
						G9.lastAim = plan.target
						G9.redirN = G9.redirN + 1
						return oldThrow(self, a1, plan.ncf, plan.naim, a4, a5, a6, claim, a8)
					end
					return oldThrow(self, a1, a2, a3, a4, a5, a6, a7, a8)
				end)
			end
			if G9.remoteTp then
				local oldTp
				oldTp = hookfunction(G9.remoteTp.FireServer, function(self, ...)
					G9.tpN = G9.tpN + 1
					G9.lastTpFireAt = os.clock()
					G9.tpPending = false
					G9.stuckTarget = nil
					return oldTp(self, ...)
				end)
			end
		elseif IS_G6 then
			if G6.remoteSwing then
				local oldSwing
				oldSwing = hookfunction(G6.remoteSwing.FireServer, function(self, aimPos, swingId)
					if Config.WcAura.Enabled and G6.kaAimPos then
						G6.pendingSwingId = swingId
						G6.reportedSwing = nil
						G6.swingN = (G6.swingN or 0) + 1
						G6.lastSwingAt = os.clock()
						G6.manualId = math.max(tonumber(G6.manualId) or 0, tonumber(swingId) or 0)
						return oldSwing(self, G6.kaAimPos, swingId)
					end
					return oldSwing(self, aimPos, swingId)
				end)
			end
			if G6.remoteHit then
				local oldReport
				oldReport = hookfunction(G6.remoteHit.FireServer, function(self, hits, flags, swingId)
					if Config.WcAura.Enabled and type(hits) == "table" then
						pcall(G6.appendHits, hits)
					end
					G6.reportedSwing = swingId
					G6.reportN = (G6.reportN or 0) + 1
					return oldReport(self, hits, flags, swingId)
				end)
			end
		elseif IS_G4 then
			if G4.remoteShoot then
				local oldShoot
				oldShoot = hookfunction(G4.remoteShoot.FireServer, function(self, payload)
					if type(payload) == "table" and typeof(payload.dir) == "Vector3" then
						pcall(G4.silentModifyShoot, payload)
					end
					return oldShoot(self, payload)
				end)
			end
			if G4.remoteHit then
				local oldHit
				oldHit = hookfunction(G4.remoteHit.FireServer, function(self, payload)
					if type(payload) == "table" and payload.seq ~= nil then
						if G4.forgedHit[payload] then
							G4.forgedHit[payload] = nil
						elseif G4.silentSeqs[payload.seq] ~= nil then
							return
						end
					end
					return oldHit(self, payload)
				end)
			end
		elseif IS_G3 then
			if g3FireRemote then
				local oldFire
				oldFire = hookfunction(g3FireRemote.FireServer, function(self, slot, origin, dir, info)
					local okR, ndir, ninfo = pcall(g3RewritePayload, origin, dir, info)
					if okR and ndir and ninfo then
						local st = silentTarget
						if st and st.position then
							local p = st.position
							print(string.format("[Nyx] silent Fire -> %s (%.1f, %.1f, %.1f)",
								tostring(st.partName or "?"), p.X, p.Y, p.Z))
						end
						return oldFire(self, slot, origin, ndir, ninfo)
					end
					return oldFire(self, slot, origin, dir, info)
				end)
			end
		elseif IS_G2 then
			local oldSphere = hookfunction(Workspace.Spherecast, function(self, origin, radius, direction, params)
				local okT, ndir = pcall(tryRedirectG2, origin, direction, params)
				if okT and ndir then return oldSphere(self, origin, radius, ndir, params) end
				return oldSphere(self, origin, radius, direction, params)
			end)
		else
			oldRaycast = hookfunction(Workspace.Raycast, function(self, origin, direction, params)
				local okT, ndir = pcall(tryRedirect, self, origin, direction, params)
				if okT and ndir then return oldRaycast(self, origin, ndir, params) end
				return oldRaycast(self, origin, direction, params)
			end)
		end
	end)
end

Players.PlayerRemoving:Connect(destroyESP)

--═════════════════════════════ UI CORE ═════════════════════════════
--  Visual estilo Rayfield (tema Default/dark):
--   · topbar 45 com título e botões no canto direito
--   · tabs em pílula numa linha horizontal abaixo da topbar
--   · linhas arredondadas (bg 35,35,35 + stroke 50,50,50)
--   · switch pílula com knob circular, azul quando ligado
--   · slider com barra azul e valor escrito dentro

local TextService = game:GetService("TextService")

local T = {
	text       = Color3.fromRGB(240, 240, 240),
	muted      = Color3.fromRGB(178, 178, 178),
	bg         = Color3.fromRGB(25, 25, 25),
	topbar     = Color3.fromRGB(34, 34, 34),
	divider    = Color3.fromRGB(45, 45, 45),

	tabBg      = Color3.fromRGB(80, 80, 80),
	tabStroke  = Color3.fromRGB(85, 85, 85),
	tabSel     = Color3.fromRGB(210, 210, 210),
	tabText    = Color3.fromRGB(240, 240, 240),
	tabTextSel = Color3.fromRGB(50, 50, 50),

	elem       = Color3.fromRGB(35, 35, 35),
	elemHover  = Color3.fromRGB(40, 40, 40),
	elemStroke = Color3.fromRGB(50, 50, 50),

	sliderBg   = Color3.fromRGB(30, 30, 30),
	sliderProg = Color3.fromRGB(50, 138, 220),
	sliderStrk = Color3.fromRGB(58, 163, 255),

	toggleBg   = Color3.fromRGB(30, 30, 30),
	toggleOn   = Color3.fromRGB(0, 146, 214),
	toggleOff  = Color3.fromRGB(100, 100, 100),
	onStrk     = Color3.fromRGB(0, 170, 255),
	offStrk    = Color3.fromRGB(125, 125, 125),
	onOuter    = Color3.fromRGB(100, 100, 100),
	offOuter   = Color3.fromRGB(65, 65, 65),

	dropSel    = Color3.fromRGB(26, 66, 100),
	dropUnsel  = Color3.fromRGB(30, 30, 30),
	dropHover  = Color3.fromRGB(48, 48, 48),
	dropStroke = Color3.fromRGB(46, 46, 46),
}

local FONT   = Enum.Font.Gotham
local FONT_B = Enum.Font.GothamSemibold
local EASE   = TweenInfo.new(0.22, Enum.EasingStyle.Exponential)
local EASE3  = TweenInfo.new(0.3, Enum.EasingStyle.Exponential)
local EASE4  = TweenInfo.new(0.4, Enum.EasingStyle.Exponential)
local EASE6  = TweenInfo.new(0.6, Enum.EasingStyle.Exponential)
local EASE7  = TweenInfo.new(0.7, Enum.EasingStyle.Exponential)

local function new(class, props)
	local o = Instance.new(class)
	for k, v in pairs(props) do
		if k ~= "Parent" then o[k] = v end
	end
	if props.Parent then o.Parent = props.Parent end
	return o
end

local function corner(parent, r)
	return new("UICorner", { CornerRadius = UDim.new(0, r), Parent = parent })
end

local function strokeOf(parent, color, thickness, transparency)
	return new("UIStroke", {
		Color = color or T.elemStroke,
		Thickness = thickness or 1,
		Transparency = transparency or 0,
		Parent = parent,
	})
end

local function tween(obj, props, info)
	TweenService:Create(obj, info or EASE, props):Play()
end

local function resolveGuiParent()
	local ok, h = pcall(function() return gethui and gethui() end)
	if ok and h then return h end
	local ok2, cg = pcall(function() return game:GetService("CoreGui") end)
	if ok2 and cg then return cg end
	return LocalPlayer:WaitForChild("PlayerGui")
end

ScreenGui = new("ScreenGui", {
	Name           = "NyxHub",
	ResetOnSpawn   = false,
	IgnoreGuiInset = true,
	DisplayOrder   = 9999,
})

local attached = pcall(function() ScreenGui.Parent = resolveGuiParent() end)
if not attached or not ScreenGui.Parent then
	ScreenGui.Parent = LocalPlayer:WaitForChild("PlayerGui")
end

-- Jogo 3: o ClientIntegrity varre ScreenGui nova no PlayerGui (nome com
-- "hub"/textos viram relatorio no ClientPulse). gethui() resolve; se cair
-- no PlayerGui, usa um nome da allowlist dele.
if IS_G3 then
	local okPG, pg = pcall(function() return LocalPlayer:FindFirstChild("PlayerGui") end)
	if okPG and pg and ScreenGui.Parent == pg then
		ScreenGui.Name = "Chat"
	end
end

--────────────────────────── JANELA ────────────────────────────────

-- ScreenGui.AbsoluteSize vem em unidades de GUI (no mobile o Roblox
-- escala offsets pela densidade — 2.8x aqui). ViewportSize vem em px
-- físicos e não pode ser usado direto no tamanho da janela.
local guiSize = ScreenGui.AbsoluteSize
local tries = 0
while (guiSize.X <= 0 or guiSize.Y <= 0) and tries < 30 do
	tries = tries + 1
	task.wait()
	guiSize = ScreenGui.AbsoluteSize
end
if guiSize.X <= 0 or guiSize.Y <= 0 then
	guiSize = Camera.ViewportSize
end

local WIN_W = math.clamp(math.floor(guiSize.X * 0.62), 300, 500)
local WIN_H = math.clamp(math.floor(guiSize.Y * 0.85), 240, 330)


local Main = new("Frame", {
	Name             = "Main",
	Parent           = ScreenGui,
	BackgroundColor3 = T.bg,
	BorderSizePixel  = 0,
	Size             = UDim2.new(0, WIN_W, 0, WIN_H),
	Position         = UDim2.new(0.5, -WIN_W / 2, 0.5, -WIN_H / 2),
	ClipsDescendants = true,
})
corner(Main, 12)
strokeOf(Main, T.elemStroke, 1)

local TOP_H = 45
local TAB_H = 40

local Topbar = new("Frame", {
	Name             = "Topbar",
	Parent           = Main,
	BackgroundColor3 = T.topbar,
	BorderSizePixel  = 0,
	Size             = UDim2.new(1, 0, 0, TOP_H),
})
corner(Topbar, 12)
-- tampa os cantos de baixo da topbar (só os de cima ficam arredondados)
new("Frame", {
	Parent           = Topbar,
	BackgroundColor3 = T.topbar,
	BorderSizePixel  = 0,
	Size             = UDim2.new(1, 0, 0, 12),
	Position         = UDim2.new(0, 0, 1, -12),
	ZIndex           = 0,
})
-- titulo com o nome do jogo (MarketplaceService; se falhar fica so Nyx Hub)
;(function()
	local title = new("TextLabel", {
		Parent           = Topbar,
		BackgroundTransparency = 1,
		Position         = UDim2.new(0, 15, 0, 0),
		Size             = UDim2.new(1, -100, 1, 0),
		Text             = "Nyx Hub",
		Font             = FONT_B,
		TextSize         = 15,
		TextColor3       = T.text,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextTruncate     = Enum.TextTruncate.AtEnd,
	})
	local placeId = game.PlaceId
	task.spawn(function()
		local okI, info = pcall(function()
			return game:GetService("MarketplaceService"):GetProductInfo(placeId)
		end)
		if okI and type(info) == "table" and type(info.Name) == "string" and info.Name ~= "" then
			pcall(function()
				if title.Parent then title.Text = "Nyx Hub · " .. info.Name end
			end)
		end
	end)
end)()
new("Frame", {
	Parent           = Topbar,
	BackgroundColor3 = T.divider,
	BorderSizePixel  = 0,
	Size             = UDim2.new(1, 0, 0, 1),
	Position         = UDim2.new(0, 0, 1, -1),
	ZIndex           = 2,
})

local function topBtn(text, xOff, cb)
	local b = new("TextButton", {
		Parent           = Topbar,
		BackgroundTransparency = 1,
		Position         = UDim2.new(1, xOff, 0, 0),
		Size             = UDim2.new(0, 34, 1, 0),
		Text             = text,
		Font             = FONT,
		TextSize         = 17,
		TextColor3       = T.muted,
		AutoButtonColor  = false,
	})
	b.MouseEnter:Connect(function() tween(b, { TextColor3 = T.text }, EASE4) end)
	b.MouseLeave:Connect(function() tween(b, { TextColor3 = T.muted }, EASE4) end)
	b.MouseButton1Click:Connect(cb)
	return b
end

local Square -- criado mais abaixo, na seção do quadrado minimizado
local TabRow, PageHolder -- criados abaixo
local Minimised = false

local function minimise()
	if Minimised then return end
	Minimised = true
	Main.Visible = false
	Square.Visible = true
end

local function restore()
	if not Minimised then return end
	Minimised = false
	Square.Visible = false
	Main.Visible = true
end

local closed = false
local function closeUI()
	if closed then return end
	closed = true
	if bound then
		pcall(function() RunService:UnbindFromRenderStep("NyxAimbot") end)
	elseif renderConn then
		renderConn:Disconnect()
	end
	silentAlive = false
	if g3CamHold then pcall(g3RestoreCamera) end
	if IS_G3 then pcall(g3SkinShutdown) end
	if IS_G3 then pcall(g3RestoreHitboxes) end
	if IS_G4 then
		pcall(G4.steerFacing, nil)
		pcall(G4.clearHitboxes)
		pcall(G4.clearChestESP)
	end
	if IS_G6 then pcall(G6.shutdown) end
	if IS_G7 then pcall(G7.shutdown) end
	if IS_G8 then pcall(G8.shutdown) end
	if IS_G9 then pcall(G9.shutdown) end
	if NYX_IS_G10 then
		local g10 = rawget(_G, "__NyxG10")
		if g10 and g10.shutdown then pcall(g10.shutdown) end
	end
	if NYX_IS_G11 then
		local g11 = rawget(_G, "__NyxG11")
		if g11 and g11.shutdown then pcall(g11.shutdown) end
	end
	if NYX_IS_G12 then
		local g12 = rawget(_G, "__NyxG12")
		if g12 and g12.shutdown then pcall(g12.shutdown) end
	end
	if NYX_IS_G13 then
		local g13 = rawget(_G, "__NyxG13")
		if g13 and g13.shutdown then pcall(g13.shutdown) end
	end
	if NYX_IS_G14 then
		local g14 = rawget(_G, "__NyxG14")
		if g14 and g14.shutdown then pcall(g14.shutdown) end
	end
	if NYX_IS_G15 then
		local g15 = rawget(_G, "__NyxG15")
		if g15 and g15.shutdown then pcall(g15.shutdown) end
	end
	if NYX_IS_G16 then
		local g16 = rawget(_G, "__NyxG16")
		if g16 and g16.shutdown then pcall(g16.shutdown) end
	end
	if g3FireBtnConn then pcall(function() g3FireBtnConn:Disconnect() end) end
	if g3MouseConn then pcall(function() g3MouseConn:Disconnect() end) end
	if oldRaycast and hookfunction then pcall(hookfunction, Workspace.Raycast, oldRaycast) end
	if hookRestore then pcall(hookRestore) end
	fovCircle:Remove()
	for player, obj in pairs(ESPObjects) do
		obj.box:Remove()
		obj.tracer:Remove()
		obj.highlight:Destroy()
		ESPObjects[player] = nil
	end
	ScreenGui:Destroy()
end

local MinBtn   = topBtn("—", -68, function() minimise() end)
local CloseBtn = topBtn("×", -34, function() closeUI() end)

-- tabs em pílula, linha horizontal abaixo da topbar
TabRow = new("Frame", {
	Name             = "TabRow",
	Parent           = Main,
	BackgroundTransparency = 1,
	Size             = UDim2.new(1, 0, 0, TAB_H),
	Position         = UDim2.new(0, 0, 0, TOP_H),
})
new("UIListLayout", {
	Parent              = TabRow,
	FillDirection       = Enum.FillDirection.Horizontal,
	Padding             = UDim.new(0, 6),
	SortOrder           = Enum.SortOrder.LayoutOrder,
	VerticalAlignment   = Enum.VerticalAlignment.Center,
	HorizontalAlignment = Enum.HorizontalAlignment.Left,
})
new("UIPadding", { Parent = TabRow, PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) })

PageHolder = new("Frame", {
	Name             = "Pages",
	Parent           = Main,
	BackgroundTransparency = 1,
	Size             = UDim2.new(1, 0, 1, -(TOP_H + TAB_H)),
	Position         = UDim2.new(0, 0, 0, TOP_H + TAB_H),
})

--────────────────────────── PÁGINAS ───────────────────────────────

local orderCounter = setmetatable({}, { __mode = "k" })
local function nextOrder(page)
	local n = (orderCounter[page] or 0) + 1
	orderCounter[page] = n
	return n
end

local function newPage(name)
	local page = new("ScrollingFrame", {
		Name                 = name,
		Parent               = PageHolder,
		BackgroundTransparency = 1,
		BorderSizePixel      = 0,
		Size                 = UDim2.new(1, 0, 1, 0),
		CanvasSize           = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize  = Enum.AutomaticSize.Y,
		ScrollBarThickness   = 2,
		ScrollBarImageColor3 = Color3.fromRGB(70, 70, 70),
		ScrollingDirection   = Enum.ScrollingDirection.Y,
		ElasticBehavior      = Enum.ElasticBehavior.Never,
		Visible              = false,
	})
	new("UIListLayout", {
		Parent    = page,
		Padding   = UDim.new(0, 5),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	new("UIPadding", {
		Parent        = page,
		PaddingTop    = UDim.new(0, 2),
		PaddingBottom = UDim.new(0, 14),
		PaddingLeft   = UDim.new(0, 10),
		PaddingRight  = UDim.new(0, 10),
	})
	return page
end

local tabs = {}
local currentTab = nil

local function selectTab(entry)
	currentTab = entry
	for _, t in ipairs(tabs) do
		local active = (t == entry)
		tween(t.btn, {
			BackgroundColor3       = active and T.tabSel or T.tabBg,
			BackgroundTransparency = active and 0 or 0.7,
			TextColor3             = active and T.tabTextSel or T.tabText,
			TextTransparency       = active and 0 or 0.2,
		}, EASE7)
		tween(t.stroke, { Transparency = active and 1 or 0.5 }, EASE7)
		t.page.Visible = active
	end
end

local function newTab(pageName, labelText)
	local page = newPage(pageName)

	local textBounds = TextService:GetTextSize(labelText, 13, FONT, Vector2.new(1000, 100))
	local w = math.floor(textBounds.X) + 30

	local btn = new("TextButton", {
		Parent           = TabRow,
		Size             = UDim2.new(0, w, 0, 28),
		BackgroundColor3 = T.tabBg,
		BackgroundTransparency = 0.7,
		BorderSizePixel  = 0,
		Text             = labelText,
		Font             = FONT,
		TextSize         = 13,
		TextColor3       = T.tabText,
		TextTransparency = 0.2,
		AutoButtonColor  = false,
		LayoutOrder      = #tabs + 1,
	})
	corner(btn, 14)
	local st = strokeOf(btn, T.tabStroke, 1, 0.5)

	local entry = { page = page, btn = btn, stroke = st }
	table.insert(tabs, entry)

	btn.MouseButton1Click:Connect(function()
		selectTab(entry)
	end)

	return page
end

--────────────────────────── ELEMENTOS ─────────────────────────────

local ROW_H = 36
local firstSection = setmetatable({}, { __mode = "k" })

local function section(page, text)
	if firstSection[page] then
		new("Frame", {
			Parent = page,
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 8),
			LayoutOrder = nextOrder(page),
		})
	end
	firstSection[page] = true

	return new("TextLabel", {
		Parent           = page,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 20),
		Text             = text,
		Font             = FONT,
		TextSize         = 13,
		TextColor3       = T.text,
		TextTransparency = 0.4,
		TextXAlignment   = Enum.TextXAlignment.Left,
		LayoutOrder      = nextOrder(page),
	})
end

local function toggle(page, name, default, callback)
	local on = default

	local row = new("TextButton", {
		Parent           = page,
		Size             = UDim2.new(1, 0, 0, ROW_H),
		BackgroundColor3 = T.elem,
		BorderSizePixel  = 0,
		Text             = "",
		AutoButtonColor  = false,
		LayoutOrder      = nextOrder(page),
	})
	corner(row, 7)
	local rowStroke = strokeOf(row, T.elemStroke, 1)

	new("TextLabel", {
		Parent           = row,
		BackgroundTransparency = 1,
		Position         = UDim2.new(0, 12, 0, 0),
		Size             = UDim2.new(1, -70, 1, 0),
		Text             = name,
		Font             = FONT,
		TextSize         = 14,
		TextColor3       = T.text,
		TextXAlignment   = Enum.TextXAlignment.Left,
	})

	local sw = new("Frame", {
		Parent           = row,
		BackgroundColor3 = T.toggleBg,
		BorderSizePixel  = 0,
		Size             = UDim2.new(0, 44, 0, 22),
		Position         = UDim2.new(1, -10, 0.5, 0),
		AnchorPoint      = Vector2.new(1, 0.5),
	})
	corner(sw, 11)
	local swStroke = strokeOf(sw, T.offOuter, 1)

	local knob = new("Frame", {
		Parent           = sw,
		BackgroundColor3 = T.toggleOff,
		BorderSizePixel  = 0,
		Size             = UDim2.new(0, 17, 0, 17),
		AnchorPoint      = Vector2.new(0.5, 0.5),
		Position         = UDim2.new(0, 12, 0.5, 0),
	})
	corner(knob, 9)
	local knobStroke = strokeOf(knob, T.offStrk, 1)

	local function apply(v, animate, fire, flash)
		on = v
		local pos = on and UDim2.new(1, -12, 0.5, 0) or UDim2.new(0, 12, 0.5, 0)
		if animate then
			tween(knob, { Position = pos }, TweenInfo.new(on and 0.5 or 0.45, Enum.EasingStyle.Quart, Enum.EasingDirection.Out))
			tween(knob, { BackgroundColor3 = on and T.toggleOn or T.toggleOff }, TweenInfo.new(0.8, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out))
			tween(knobStroke, { Color = on and T.onStrk or T.offStrk }, TweenInfo.new(0.55, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out))
			tween(swStroke, { Color = on and T.onOuter or T.offOuter }, TweenInfo.new(0.55, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out))
		else
			knob.Position = pos
			knob.BackgroundColor3 = on and T.toggleOn or T.toggleOff
			knobStroke.Color = on and T.onStrk or T.offStrk
			swStroke.Color = on and T.onOuter or T.offOuter
		end
		if flash then
			tween(row, { BackgroundColor3 = T.elemHover }, EASE6)
			tween(rowStroke, { Transparency = 1 }, EASE6)
			task.delay(0.1, function()
				tween(row, { BackgroundColor3 = T.elem }, EASE6)
				tween(rowStroke, { Transparency = 0 }, EASE6)
			end)
		end
		if fire and callback then callback(on) end
	end

	apply(default, false, false, false)

	row.MouseEnter:Connect(function() tween(row, { BackgroundColor3 = T.elemHover }, EASE6) end)
	row.MouseLeave:Connect(function() tween(row, { BackgroundColor3 = T.elem }, EASE6) end)
	row.MouseButton1Click:Connect(function()
		apply(not on, true, true, true)
	end)

	return { Set = function(v) apply(v, true, false, false) end }
end

local function dropdown(page, name, options, default, callback, multiple)
	local multiple = multiple == true
	local current
	if multiple then
		current = {}
		if type(default) == "table" then
			for _, v in ipairs(default) do current[v] = true end
		elseif default then
			current[default] = true
		end
	else
		current = default or options[1]
	end
	local open = false
	local debounce = false

	local function isSel(opt)
		if multiple then return current[opt] == true end
		return opt == current
	end

	local function headerText()
		if not multiple then return current end
		local n, last = 0, nil
		for _, o in ipairs(options) do
			if current[o] then n = n + 1; last = o end
		end
		if n == 0 then return "None" end
		if n == 1 then return last end
		return "Various"
	end

	local function selectedList()
		local out = {}
		for _, o in ipairs(options) do
			if current[o] then table.insert(out, o) end
		end
		return out
	end

	local OPT_H = 30
	local PAD   = 5
	local listH = (#options * OPT_H) + ((#options - 1) * 3) + (PAD * 2)
	local closedH = ROW_H
	local openH   = ROW_H + listH

	-- o elemento em si cresce (acordeão), igual o Rayfield
	local box = new("Frame", {
		Parent           = page,
		Size             = UDim2.new(1, 0, 0, closedH),
		BackgroundColor3 = T.elem,
		BorderSizePixel  = 0,
		ClipsDescendants = true,
		LayoutOrder      = nextOrder(page),
	})
	corner(box, 7)
	local boxStroke = strokeOf(box, T.elemStroke, 1)

	local head = new("TextButton", {
		Parent           = box,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, ROW_H),
		Text             = "",
		AutoButtonColor  = false,
		ZIndex           = 2,
	})

	new("TextLabel", {
		Parent           = head,
		BackgroundTransparency = 1,
		Position         = UDim2.new(0, 12, 0, 0),
		Size             = UDim2.new(1, -140, 1, 0),
		Text             = name,
		Font             = FONT,
		TextSize         = 14,
		TextColor3       = T.text,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextTruncate     = Enum.TextTruncate.AtEnd,
	})

	-- valor selecionado visivel no cabecalho (antes ficava fora da caixa)
	local valueLabel = new("TextLabel", {
		Parent           = head,
		BackgroundTransparency = 1,
		AnchorPoint      = Vector2.new(1, 0),
		Position         = UDim2.new(1, -28, 0, 0),
		Size             = UDim2.new(0, 96, 1, 0),
		Text             = headerText(),
		Font             = FONT,
		TextSize         = 13,
		TextColor3       = Color3.fromRGB(215, 215, 215),
		TextXAlignment   = Enum.TextXAlignment.Right,
		TextTruncate     = Enum.TextTruncate.AtEnd,
	})

	local chevron = new("TextLabel", {
		Parent           = head,
		BackgroundTransparency = 1,
		Position         = UDim2.new(1, -16, 0.5, 0),
		AnchorPoint      = Vector2.new(0.5, 0.5),
		Size             = UDim2.new(0, 14, 0, 20),
		Text             = "v",
		Font             = FONT_B,
		TextSize         = 10,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Center,
	})

	local list = new("ScrollingFrame", {
		Parent               = box,
		BackgroundTransparency = 1,
		BorderSizePixel      = 0,
		Position             = UDim2.new(0, 0, 0, ROW_H),
		Size                 = UDim2.new(1, 0, 0, listH),
		CanvasSize           = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize  = Enum.AutomaticSize.Y,
		ScrollBarThickness   = 2,
		ScrollBarImageColor3 = Color3.fromRGB(70, 70, 70),
		ScrollingDirection   = Enum.ScrollingDirection.Y,
		ElasticBehavior      = Enum.ElasticBehavior.Never,
		Visible              = false,
		ZIndex               = 1,
	})
	new("UIListLayout", {
		Parent    = list,
		Padding   = UDim.new(0, 3),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	new("UIPadding", {
		Parent        = list,
		PaddingTop    = UDim.new(0, PAD),
		PaddingBottom = UDim.new(0, PAD),
		PaddingLeft   = UDim.new(0, PAD),
		PaddingRight  = UDim.new(0, PAD),
	})

	local items = {}
	local closeList

	local function styleItem(it, hover)
		local s = isSel(it.opt)
		tween(it.btn, {
			BackgroundColor3 = s and T.dropSel or (hover and T.dropHover or T.dropUnsel),
			TextColor3       = s and T.text or T.muted,
		}, EASE3)
		it.btn.Font = s and FONT_B or FONT
		tween(it.dot, { BackgroundTransparency = s and 0 or 1 }, EASE3)
		tween(it.stroke, { Transparency = s and 1 or 0 }, EASE3)
	end

	for i, opt in ipairs(options) do
		local sel = isSel(opt)
		local item = new("TextButton", {
			Parent           = list,
			Size             = UDim2.new(1, 0, 0, OPT_H),
			BackgroundColor3 = sel and T.dropSel or T.dropUnsel,
			BackgroundTransparency = 1,
			BorderSizePixel  = 0,
			Text             = opt,
			Font             = sel and FONT_B or FONT,
			TextSize         = 13,
			TextColor3       = sel and T.text or T.muted,
			TextTransparency = 1,
			TextXAlignment   = Enum.TextXAlignment.Left,
			AutoButtonColor  = false,
			LayoutOrder      = i,
			ZIndex           = 2,
		})
		corner(item, 5)
		new("UIPadding", {
			Parent        = item,
			PaddingLeft   = UDim.new(0, 10),
			PaddingRight  = UDim.new(0, 22),
		})
		local itemStroke = strokeOf(item, T.dropStroke, 1, 1)
		-- bolinha azul marca o item selecionado (visivel mesmo com o valor no cabecalho)
		local dot = new("Frame", {
			Parent               = item,
			BackgroundColor3     = T.sliderProg,
			BackgroundTransparency = 1,
			BorderSizePixel      = 0,
			AnchorPoint          = Vector2.new(1, 0.5),
			Position             = UDim2.new(1, -12, 0.5, 0),
			Size                 = UDim2.new(0, 8, 0, 8),
			ZIndex               = 3,
		})
		corner(dot, 4)
		local entry = { btn = item, stroke = itemStroke, opt = opt, dot = dot }
		items[i] = entry

		item.MouseEnter:Connect(function()
			if open and not isSel(opt) then
				tween(item, { BackgroundColor3 = T.dropHover }, EASE3)
			end
		end)
		item.MouseLeave:Connect(function()
			if open then styleItem(entry, false) end
		end)

		item.MouseButton1Click:Connect(function()
			if debounce or not open then return end
			if multiple then
				current[opt] = (not current[opt]) or nil
				styleItem(entry, false)
				valueLabel.Text = headerText()
				if callback then callback(selectedList()) end
				return
			end
			if opt == current then
				closeList()
				return
			end
			current = opt
			valueLabel.Text = opt
			for _, other in ipairs(items) do styleItem(other, false) end
			if callback then callback(opt) end
			closeList()
		end)
	end

	local function openList()
		if debounce or open then return end
		open = true
		list.Visible = true
		tween(box, { Size = UDim2.new(1, 0, 0, openH) }, TweenInfo.new(0.5, Enum.EasingStyle.Exponential))
		tween(chevron, { Rotation = 180 }, EASE7)
		for _, it in ipairs(items) do
			tween(it.btn, { BackgroundTransparency = 0, TextTransparency = 0 }, EASE3)
			local s = isSel(it.opt)
			tween(it.dot, { BackgroundTransparency = s and 0 or 1 }, EASE3)
			tween(it.stroke, { Transparency = s and 1 or 0 }, EASE3)
		end
	end

	closeList = function()
		if debounce or not open then return end
		debounce = true
		open = false
		tween(box, { Size = UDim2.new(1, 0, 0, closedH) }, TweenInfo.new(0.5, Enum.EasingStyle.Exponential))
		tween(chevron, { Rotation = 0 }, EASE7)
		for _, it in ipairs(items) do
			tween(it.btn, { BackgroundTransparency = 1, TextTransparency = 1 }, EASE3)
			tween(it.stroke, { Transparency = 1 }, EASE3)
			tween(it.dot, { BackgroundTransparency = 1 }, EASE3)
		end
		task.delay(0.35, function()
			list.Visible = false
			debounce = false
		end)
	end

	head.MouseButton1Click:Connect(function()
		tween(box, { BackgroundColor3 = T.elemHover }, EASE4)
		tween(boxStroke, { Transparency = 1 }, EASE4)
		task.delay(0.1, function()
			tween(box, { BackgroundColor3 = T.elem }, EASE4)
			tween(boxStroke, { Transparency = 0 }, EASE4)
			if open then closeList() else openList() end
		end)
	end)

	head.MouseEnter:Connect(function()
		if not open then tween(box, { BackgroundColor3 = T.elemHover }, EASE6) end
	end)
	head.MouseLeave:Connect(function()
		tween(box, { BackgroundColor3 = T.elem }, EASE6)
	end)

	return {
		Set = function(v)
			if multiple then
				current = {}
				for _, o in ipairs(v) do current[o] = true end
			else
				current = v
			end
			valueLabel.Text = headerText()
			for _, it in ipairs(items) do
				local s = isSel(it.opt)
				it.btn.BackgroundColor3 = s and T.dropSel or T.dropUnsel
				it.btn.TextColor3 = s and T.text or T.muted
				it.btn.Font = s and FONT_B or FONT
				it.dot.BackgroundTransparency = s and 0 or 1
			end
		end
	}
end

local function slider(page, name, min, max, inc, default, suffix, callback)
	local value = default
	local isInt = inc >= 1

	local row = new("Frame", {
		Parent           = page,
		Size             = UDim2.new(1, 0, 0, 40),
		BackgroundColor3 = T.elem,
		BorderSizePixel  = 0,
		LayoutOrder      = nextOrder(page),
	})
	corner(row, 7)
	strokeOf(row, T.elemStroke, 1)

	new("TextLabel", {
		Parent           = row,
		BackgroundTransparency = 1,
		Position         = UDim2.new(0, 12, 0, 0),
		Size             = UDim2.new(0.45, -12, 1, 0),
		Text             = name,
		Font             = FONT,
		TextSize         = 14,
		TextColor3       = T.text,
		TextXAlignment   = Enum.TextXAlignment.Left,
	})

	local track = new("Frame", {
		Parent           = row,
		BackgroundColor3 = T.sliderBg,
		BorderSizePixel  = 0,
		Position         = UDim2.new(0.46, 0, 0.5, 0),
		AnchorPoint      = Vector2.new(0, 0.5),
		Size             = UDim2.new(0.54, -12, 0, 22),
	})
	corner(track, 6)
	local trackStroke = strokeOf(track, T.sliderStrk, 1, 0.35)

	local fill = new("Frame", {
		Parent           = track,
		BackgroundColor3 = T.sliderProg,
		BorderSizePixel  = 0,
		Size             = UDim2.new(0, 0, 1, 0),
	})
	corner(fill, 6)
	local fillStroke = strokeOf(fill, T.sliderStrk, 1, 0)

	local valueLabel = new("TextLabel", {
		Parent           = track,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 1, 0),
		Text             = "",
		Font             = FONT,
		TextSize         = 12,
		TextColor3       = T.text,
		TextXAlignment   = Enum.TextXAlignment.Center,
		ZIndex           = 2,
	})

	local hit = new("TextButton", {
		Parent           = row,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 1, 0),
		Text             = "",
		AutoButtonColor  = false,
		ZIndex           = 3,
	})

	local function apply(v, info, fire)
		value = v
		local frac = math.clamp((value - min) / (max - min), 0, 1)
		local target = UDim2.new(frac, 0, 1, 0)
		if info then
			tween(fill, { Size = target }, info)
		else
			fill.Size = target
		end
		local shown = isInt and tostring(math.floor(value + 0.5)) or string.format("%.2f", value)
		valueLabel.Text = shown .. (suffix or "")
		if fire and callback then callback(value) end
	end

	local dragging = false

	local function fromInput(pos)
		local ap = track.AbsolutePosition
		local w  = track.AbsoluteSize.X
		if w <= 0 then return end
		local pct = math.clamp((pos.X - ap.X) / w, 0, 1)
		local raw = min + (max - min) * pct
		local snapped = math.floor(raw / inc + 0.5) * inc
		snapped = math.clamp(snapped, min, max)
		snapped = math.floor(snapped * 1000 + 0.5) / 1000
		if snapped ~= value then
			apply(snapped, TweenInfo.new(0.15, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out), true)
		end
	end

	-- só começa o arrasto se o toque estiver em cima da barra (X dentro da track)
	hit.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			local ap, asz = track.AbsolutePosition, track.AbsoluteSize
			if input.Position.X < ap.X or input.Position.X > ap.X + asz.X then return end
			dragging = true
			tween(trackStroke, { Transparency = 1 }, EASE6)
			tween(fillStroke, { Transparency = 1 }, EASE6)
			fromInput(input.Position)
		end
	end)

	UserInputService.InputChanged:Connect(function(input)
		if not dragging then return end
		if input.UserInputType == Enum.UserInputType.MouseMovement
			or input.UserInputType == Enum.UserInputType.Touch then
			fromInput(input.Position)
		end
	end)

	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			if dragging then
				dragging = false
				tween(trackStroke, { Transparency = 0.35 }, EASE6)
				tween(fillStroke, { Transparency = 0 }, EASE6)
			end
		end
	end)

	hit.MouseEnter:Connect(function() tween(row, { BackgroundColor3 = T.elemHover }, EASE6) end)
	hit.MouseLeave:Connect(function() tween(row, { BackgroundColor3 = T.elem }, EASE6) end)

	apply(default, nil, false)

	return { Set = function(v) apply(v, TweenInfo.new(0.45, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out), false) end }
end

--────────────────────── QUADRADO 50px ─────────────────────────────

Square = new("TextButton", {
	Name             = "NyxSquare",
	Parent           = ScreenGui,
	Position         = UDim2.new(0, 16, 0, 90),
	Size             = UDim2.new(0, 50, 0, 50),
	BackgroundColor3 = T.bg,
	BorderSizePixel  = 0,
	AutoButtonColor  = false,
	Active           = true,
	Text             = "N",
	Font             = FONT_B,
	TextSize         = 20,
	TextColor3       = T.text,
	Visible          = false,
	ZIndex           = 50,
})
corner(Square, 12)
strokeOf(Square, T.elemStroke, 1)

-- arrastar o quadrado / tap restaura
local sqDragging, sqStart, sqPos, sqMoved = false, nil, nil, 0

Square.InputBegan:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch then
		sqDragging = true
		sqMoved    = 0
		sqStart    = input.Position
		sqPos      = Square.Position

		input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then
				sqDragging = false
				if sqMoved < 8 then
					restore()
				end
			end
		end)
	end
end)

UserInputService.InputChanged:Connect(function(input)
	if not sqDragging then return end
	if input.UserInputType == Enum.UserInputType.MouseMovement
		or input.UserInputType == Enum.UserInputType.Touch then
		local delta = input.Position - sqStart
		if delta.Magnitude > sqMoved then sqMoved = delta.Magnitude end
		local scale = Square.AbsoluteSize.X / 50
		if scale <= 0 then scale = 1 end
		Square.Position = UDim2.new(
			sqPos.X.Scale, sqPos.X.Offset + delta.X / scale,
			sqPos.Y.Scale, sqPos.Y.Offset + delta.Y / scale
		)
	end
end)

--───────────────────── ARRASTAR A JANELA ─────────────────────────

local winDragging, winStart, winPos = false, nil, nil

UserInputService.InputBegan:Connect(function(input)
	if input.UserInputType ~= Enum.UserInputType.MouseButton1
		and input.UserInputType ~= Enum.UserInputType.Touch then return end
	if not Main.Visible then return end

	local p = input.Position

	local tap, tas = Topbar.AbsolutePosition, Topbar.AbsoluteSize
	if p.X < tap.X or p.X > tap.X + tas.X or p.Y < tap.Y or p.Y > tap.Y + tas.Y then return end

	local bap, bas = MinBtn.AbsolutePosition, MinBtn.AbsoluteSize
	if p.X >= bap.X and p.X <= bap.X + bas.X and p.Y >= bap.Y and p.Y <= bap.Y + bas.Y then return end

	local cap, cas = CloseBtn.AbsolutePosition, CloseBtn.AbsoluteSize
	if p.X >= cap.X and p.X <= cap.X + cas.X and p.Y >= cap.Y and p.Y <= cap.Y + cas.Y then return end

	winDragging = true
	winStart = p
	winPos   = Main.Position
end)

UserInputService.InputChanged:Connect(function(input)
	if not winDragging then return end
	if input.UserInputType ~= Enum.UserInputType.MouseMovement
		and input.UserInputType ~= Enum.UserInputType.Touch then return end
	local scale = Topbar.AbsoluteSize.X / WIN_W
	if scale <= 0 then scale = 1 end
	local delta = (input.Position - winStart) / scale
	Main.Position = UDim2.new(
		winPos.X.Scale, winPos.X.Offset + delta.X,
		winPos.Y.Scale, winPos.Y.Offset + delta.Y
	)
end)

UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType == Enum.UserInputType.MouseButton1
		or input.UserInputType == Enum.UserInputType.Touch then
		winDragging = false
	end
end)

--────────────────────────── CONTEÚDO ──────────────────────────────

-- Abas genéricas (Aimbot/ESP/Arena/Forja). Vai num IIFE pra não gastar
-- os ~200 locals do chunk principal; no G7 (Make Anything), G8 (luta +
-- craft) e G9 (adagas) não cria nada.
;(function()
if IS_G7 or IS_G8 or IS_G9 or NYX_IS_G10 or NYX_IS_G11 or NYX_IS_G12 or NYX_IS_G13 or NYX_IS_G14 or NYX_IS_G15 or NYX_IS_G16 then return end

local PageAimbot = newTab("Aimbot", "Aimbot")
local PageESP    = newTab("ESP", "ESP")

-- Aimbot
section(PageAimbot, "Aimbot")

toggle(PageAimbot, "Ativar aimbot", Config.Aimbot.Enabled, function(v)
	Config.Aimbot.Enabled = v
end)

local silentLabel = "Silent aim (hook Raycast)"
if IS_G2 then
	silentLabel = "Silent aim (hook Spherecast)"
elseif IS_G3 then
	silentLabel = "Silent aim (camera flick)"
elseif IS_G4 then
	silentLabel = "Silent aim"
end
if not IS_G6 then
	toggle(PageAimbot, silentLabel, Config.Silent.Enabled, function(v)
		Config.Silent.Enabled = v
	end)
end

dropdown(PageAimbot, "Parte alvo", { "Head", "Torso" }, Config.Aimbot.Part or "Head", function(v)
	Config.Aimbot.Part = v
end)

slider(PageAimbot, "FOV", 20, 600, 1, math.clamp(Config.Aimbot.FOV or 130, 20, 600), " px", function(v)
	Config.Aimbot.FOV = v
end)

slider(PageAimbot, "Velocidade do aim", 5, 100, 1, math.clamp(math.floor((Config.Aimbot.Speed or 0.30) * 100 + 0.5), 5, 100), " %", function(v)
	Config.Aimbot.Speed = v / 100
end)

toggle(PageAimbot, "Círculo do FOV", Config.Aimbot.ShowFOV, function(v)
	Config.Aimbot.ShowFOV = v
end)

toggle(PageAimbot, "Team check", Config.Aimbot.TeamCheck, function(v)
	Config.Aimbot.TeamCheck = v
end)

toggle(PageAimbot, "Wall check", Config.Aimbot.WallCheck, function(v)
	Config.Aimbot.WallCheck = v
end)

if IS_G4 then
	section(PageAimbot, "Kill aura")

	toggle(PageAimbot, "Ativar kill aura", Config.KillAura.Enabled, function(v)
		Config.KillAura.Enabled = v
		if not v then
			G4.kaTarget = nil
			pcall(G4.steerFacing, nil)
		end
	end)
end

if IS_G3 or IS_G4 then
	section(PageAimbot, "Hitbox expander")

	toggle(PageAimbot, "Hitbox expander", Config.Expand.Enabled, function(v)
		Config.Expand.Enabled = v
		if IS_G3 then
			g3HbxAt = -10
			if not v then pcall(g3RestoreHitboxes) end
		end
		if IS_G4 and not v then pcall(G4.clearHitboxes) end
	end)

	toggle(PageAimbot, "Só cabeça (headshot)", Config.Expand.HeadOnly, function(v)
		Config.Expand.HeadOnly = v
		if IS_G3 then g3HbxAt = -10 end
		if IS_G4 then G4.hbxAt = -10 end
	end)

	slider(PageAimbot, "Escala da hitbox", 1.00, 3.00, 0.05, math.clamp(Config.Expand.Factor or 1.6, 1.0, 3.0), "x", function(v)
		Config.Expand.Factor = v
		if IS_G3 then g3HbxAt = -10 end
		if IS_G4 then G4.hbxAt = -10 end
	end)
end

if IS_G6 then
	local PageArena = newTab("Arena", "Arena")
	local PageForja = newTab("Forja", "Forja")

	section(PageArena, "Kill aura")

	toggle(PageArena, "Ativar kill aura", Config.WcAura.Enabled, function(v)
		Config.WcAura.Enabled = v
		if not v then
			if G6.attacking then pcall(G6.setAttack, false) end
			pcall(G6.restoreAim)
			G6.kaAimPos = nil
			G6.kaList = {}
			G6.pendingSwingId = nil
		end
	end)

	slider(PageArena, "Alcance da kill aura", 6, 32, 1, math.clamp(tonumber(Config.WcAura.Range) or 12, 6, 32), " studs", function(v)
		Config.WcAura.Range = v
	end)

	new("TextLabel", {
		Parent           = PageArena,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 16),
		Text             = "swing automático + HitReport em todos no raio (usa a arma equipada)",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		LayoutOrder      = nextOrder(PageArena),
	})

	section(PageArena, "Auto block")

	toggle(PageArena, "Ativar auto block", Config.WcBlock.Enabled, function(v)
		Config.WcBlock.Enabled = v
		if not v then
			G6.abUntil = 0
			if G6.abHeld then pcall(G6.setBlock, false) end
		end
	end)

	slider(PageArena, "Alcance do auto block", 6, 32, 1, math.clamp(tonumber(Config.WcBlock.Range) or 18, 6, 32), " studs", function(v)
		Config.WcBlock.Range = v
	end)

	new("TextLabel", {
		Parent           = PageArena,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 16),
		Text             = "defende sozinho quando inimigo no raio começa swing/especial (só na arena, solta após o golpe)",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		LayoutOrder      = nextOrder(PageArena),
	})

	section(PageArena, "Hitbox expander")

	toggle(PageArena, "Hitbox expander (HitRadius/HitHeight)", Config.WcHit.Enabled, function(v)
		Config.WcHit.Enabled = v
		if not v then pcall(G6.restoreHitboxes) end
	end)

	slider(PageArena, "Raio extra (HitRadius)", 0, 20, 1, math.clamp(tonumber(Config.WcHit.Radius) or 5, 0, 20), " studs", function(v)
		Config.WcHit.Radius = v
	end)

	slider(PageArena, "Altura extra (HitHeight)", 0, 20, 1, math.clamp(tonumber(Config.WcHit.Height) or 2, 0, 20), " studs", function(v)
		Config.WcHit.Height = v
	end)

	section(PageForja, "Auto craft (forja)")

	toggle(PageForja, "Auto craftar (melhor arma)", Config.WcCraft.Enabled, function(v)
		Config.WcCraft.Enabled = v
		G6.craft.done = false
		G6.craft.fails = 0
		G6.craft.lastAt = -100
		G6.askAt = -100
		if not v then
			G6.craft.gen = G6.craft.gen + 1
			G6.craft.busy = false
			G6.craft.token = nil
		end
	end)

	toggle(PageForja, "Repetir (loop)", Config.WcCraft.Loop, function(v)
		Config.WcCraft.Loop = v
		if v then G6.craft.done = false end
	end)

	toggle(PageForja, "Equipar ao craftear", Config.WcCraft.Equip, function(v)
		Config.WcCraft.Equip = v
	end)

	local formOpts = {
		"Maior DPS", "Maior alcance",
		"Sword", "Katana", "Greatsword", "Frostblade", "Spear", "Scythe", "Hammer", "Axe",
		"Daggers", "Staff", "Bow", "Trident", "Halberd", "Whip", "Flail", "Nunchaku",
		"Gauntlets", "ChainBlade", "MorningStar", "Club", "Kunai", "Crossbow",
		"Espada (Sword/Katana/Greatsword)",
	}
	local modeNow = Config.WcCraft.Mode or "Maior DPS"
	dropdown(PageForja, "Forma preferida", formOpts, modeNow, function(v)
		Config.WcCraft.Mode = v
		G6.craft.done = false
		G6.craft.fails = 0
		G6.craft.lastAt = -100
		if G6.craft.busy then
			G6.craft.gen = G6.craft.gen + 1
			G6.craft.busy = false
			G6.craft.token = nil
		end
	end)

	slider(PageForja, "Intervalo entre crafts", 1, 10, 1, math.clamp(tonumber(Config.WcCraft.Delay) or 2, 1, 10), " s", function(v)
		Config.WcCraft.Delay = v
	end)

	new("TextLabel", {
		Parent           = PageForja,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 16),
		Text             = "forma forcada escolhe os elementos que puxam pro tipo (Katana: Iron/Wind/Ice/Gold/Light); strike PERFEITO",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		LayoutOrder      = nextOrder(PageForja),
	})
end
-- ESP
section(PageESP, "ESP")

dropdown(PageESP, "ESP", { "Box", "Tracer", "Highlight" }, (function()
	local sel = {}
	if Config.ESP.Box then sel[#sel + 1] = "Box" end
	if Config.ESP.Tracer then sel[#sel + 1] = "Tracer" end
	if Config.ESP.Highlight then sel[#sel + 1] = "Highlight" end
	return sel
end)(), function(sel)
	local set = {}
	for _, v in ipairs(sel) do set[v] = true end
	Config.ESP.Box = set.Box == true
	Config.ESP.Tracer = set.Tracer == true
	Config.ESP.Highlight = set.Highlight == true
end, true)

toggle(PageESP, "Team check", Config.ESP.TeamCheck, function(v)
	Config.ESP.TeamCheck = v
end)

if IS_G4 then
	section(PageESP, "Baús")

	toggle(PageESP, "ESP de baús (não abertos)", Config.Chests.Enabled, function(v)
		Config.Chests.Enabled = v
		if not v then pcall(G4.clearChestESP) end
	end)

	new("TextLabel", {
		Parent           = PageESP,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 16),
		Text             = "verde = baú normal · dourado = melhor (cache / vault / supply / cornucopia)",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		LayoutOrder      = nextOrder(PageESP),
	})
end
end)()

-- Jogo 7 (Make Anything): aba Auto — auto make, alvo opcional, intervalo
;(function()
	if not IS_G7 then return end

	local PageAuto = newTab("Auto", "Auto")
	section(PageAuto, "Auto make")

	local function targetId()
		return tonumber(Config.AutoMake.Target) or 0
	end

	local function targetText()
		local id = targetId()
		if id > 0 then return G7.itemName(id) end
		return "Todos"
	end

	local autoToggle = toggle(PageAuto, "Ativar auto make", Config.AutoMake.Enabled == true, function(v)
		Config.AutoMake.Enabled = v
		if v then
			pcall(G7.start)
		else
			pcall(G7.stop)
		end
	end)

	-- linha do alvo: abre um seletor fixo (overlay fora do ScrollingFrame)
	local targetRow = new("TextButton", {
		Parent           = PageAuto,
		Size             = UDim2.new(1, 0, 0, ROW_H),
		BackgroundColor3 = T.elem,
		BorderSizePixel  = 0,
		Text             = "",
		AutoButtonColor  = false,
		LayoutOrder      = nextOrder(PageAuto),
	})
	corner(targetRow, 7)
	strokeOf(targetRow, T.elemStroke, 1)

	new("TextLabel", {
		Parent           = targetRow,
		BackgroundTransparency = 1,
		Position         = UDim2.new(0, 12, 0, 0),
		Size             = UDim2.new(1, -150, 1, 0),
		Text             = "Item alvo (opcional)",
		Font             = FONT,
		TextSize         = 14,
		TextColor3       = T.text,
		TextXAlignment   = Enum.TextXAlignment.Left,
	})

	local targetValue = new("TextLabel", {
		Parent           = targetRow,
		BackgroundTransparency = 1,
		AnchorPoint      = Vector2.new(1, 0),
		Position         = UDim2.new(1, -12, 0, 0),
		Size             = UDim2.new(0, 128, 1, 0),
		Text             = targetText(),
		Font             = FONT,
		TextSize         = 13,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Right,
		TextTruncate     = Enum.TextTruncate.AtEnd,
	})
	targetRow.MouseEnter:Connect(function() tween(targetRow, { BackgroundColor3 = T.elemHover }, EASE6) end)
	targetRow.MouseLeave:Connect(function() tween(targetRow, { BackgroundColor3 = T.elem }, EASE6) end)

	slider(PageAuto, "Intervalo entre mixes", 0.2, 2.0, 0.1, math.clamp(tonumber(Config.AutoMake.Delay) or 0.5, 0.2, 2.0), " s", function(v)
		Config.AutoMake.Delay = v
	end)

	local syncRow = new("TextButton", {
		Parent           = PageAuto,
		Size             = UDim2.new(1, 0, 0, ROW_H),
		BackgroundColor3 = T.elem,
		BorderSizePixel  = 0,
		Text             = "Sincronizar descobertas (GetState)",
		Font             = FONT,
		TextSize         = 14,
		TextColor3       = T.text,
		AutoButtonColor  = false,
		LayoutOrder      = nextOrder(PageAuto),
	})
	corner(syncRow, 7)
	strokeOf(syncRow, T.elemStroke, 1)
	syncRow.MouseEnter:Connect(function() tween(syncRow, { BackgroundColor3 = T.elemHover }, EASE6) end)
	syncRow.MouseLeave:Connect(function() tween(syncRow, { BackgroundColor3 = T.elem }, EASE6) end)
	syncRow.MouseButton1Click:Connect(function()
		if G7.running then
			G7.syncReq = true
			G7.say("sincronizando descobertas...")
		else
			task.spawn(function()
				local ok = false
				if G7.ensure() then ok = G7.sync() end
				if ok then
					G7.updateInfo()
					G7.say("descobertas sincronizadas")
				else
					G7.say("GetState falhou (jogo ainda carregando?)")
				end
			end)
		end
	end)

	local uiStatus = new("TextLabel", {
		Parent           = PageAuto,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 16),
		Text             = G7.status,
		Font             = FONT,
		TextSize         = 12,
		TextColor3       = T.text,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextTruncate     = Enum.TextTruncate.AtEnd,
		LayoutOrder      = nextOrder(PageAuto),
	})
	local uiInfo = new("TextLabel", {
		Parent           = PageAuto,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 16),
		Text             = G7.info,
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextTruncate     = Enum.TextTruncate.AtEnd,
		LayoutOrder      = nextOrder(PageAuto),
	})
	G7.ui = { toggle = autoToggle, status = uiStatus, info = uiInfo }
	pcall(G7.updateInfo, targetId() > 0 and ("alvo: " .. G7.itemName(targetId())) or "")

	new("TextLabel", {
		Parent           = PageAuto,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 56),
		Text             = "mistura sozinho os itens ainda não descobertos: pega pares com os 2 ingredientes disponíveis e chama o Merge no servidor (o perfil grava na hora). sem alvo, descobre tudo que dá; com alvo, faz só o caminho até ele. a lista/board do jogo só mostra os novos itens ao reentrar (rejoin).",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextYAlignment   = Enum.TextYAlignment.Top,
		TextWrapped      = true,
		LayoutOrder      = nextOrder(PageAuto),
	})

	-- overlay do seletor (filho direto do Main, fora do ScrollingFrame)
	local overlay = new("Frame", {
		Name                   = "AutoTargetPicker",
		Parent                 = Main,
		BackgroundColor3       = Color3.fromRGB(0, 0, 0),
		BackgroundTransparency = 0.5,
		BorderSizePixel        = 0,
		Size                   = UDim2.new(1, 0, 1, 0),
		Visible                = false,
		ZIndex                 = 40,
		Active                 = true,
	})

	local panel = new("Frame", {
		Parent           = overlay,
		BackgroundColor3 = T.bg,
		BorderSizePixel  = 0,
		AnchorPoint      = Vector2.new(0.5, 0.5),
		Position         = UDim2.new(0.5, 0, 0.5, 0),
		Size             = UDim2.new(1, -28, 1, -60),
		ClipsDescendants = true,
		Active           = true,
		ZIndex           = 41,
	})
	corner(panel, 10)
	strokeOf(panel, T.elemStroke, 1)

	new("TextLabel", {
		Parent           = panel,
		BackgroundTransparency = 1,
		Position         = UDim2.new(0, 12, 0, 2),
		Size             = UDim2.new(1, -84, 0, 28),
		Text             = "Item alvo",
		Font             = FONT_B,
		TextSize         = 14,
		TextColor3       = T.text,
		TextXAlignment   = Enum.TextXAlignment.Left,
		ZIndex           = 42,
	})

	local closeBtn = new("TextButton", {
		Parent           = panel,
		BackgroundColor3 = T.elem,
		BorderSizePixel  = 0,
		Position         = UDim2.new(1, -40, 0, 4),
		Size             = UDim2.new(0, 30, 0, 24),
		Text             = "x",
		Font             = FONT_B,
		TextSize         = 14,
		TextColor3       = T.muted,
		AutoButtonColor  = false,
		ZIndex           = 43,
	})
	corner(closeBtn, 6)

	local search = new("TextBox", {
		Parent                 = panel,
		BackgroundColor3       = T.elem,
		BorderSizePixel        = 0,
		Position               = UDim2.new(0, 12, 0, 32),
		Size                   = UDim2.new(1, -24, 0, 26),
		Text                   = "",
		PlaceholderText        = "buscar item...",
		PlaceholderColor3      = T.muted,
		Font                   = FONT,
		TextSize               = 13,
		TextColor3             = T.text,
		TextXAlignment         = Enum.TextXAlignment.Left,
		ClearTextOnFocus       = false,
		ZIndex                 = 42,
	})
	corner(search, 6)
	strokeOf(search, T.elemStroke, 1)
	new("UIPadding", { Parent = search, PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) })

	local list = new("ScrollingFrame", {
		Parent                 = panel,
		BackgroundTransparency = 1,
		BorderSizePixel        = 0,
		Position               = UDim2.new(0, 4, 0, 64),
		Size                   = UDim2.new(1, -8, 1, -68),
		CanvasSize             = UDim2.new(0, 0, 0, 0),
		AutomaticCanvasSize    = Enum.AutomaticSize.Y,
		ScrollBarThickness     = 3,
		ScrollBarImageColor3   = Color3.fromRGB(70, 70, 70),
		ScrollingDirection     = Enum.ScrollingDirection.Y,
		ElasticBehavior        = Enum.ElasticBehavior.Never,
		ClipsDescendants       = true,
		Active                 = true,
		ZIndex                 = 42,
	})
	new("UIListLayout", {
		Parent    = list,
		Padding   = UDim.new(0, 4),
		SortOrder = Enum.SortOrder.LayoutOrder,
	})
	new("UIPadding", {
		Parent        = list,
		PaddingTop    = UDim.new(0, 4),
		PaddingBottom = UDim.new(0, 4),
		PaddingLeft   = UDim.new(0, 4),
		PaddingRight  = UDim.new(0, 4),
	})

	local rows = {}
	local builtCount = nil
	local ITEM_H = 32

	local function styleRow(r)
		local sel = (targetId() == r.id)
		local got = (r.id > 0 and G7.foundSet and G7.foundSet[r.id] == true)
		r.btn.BackgroundColor3 = sel and T.dropSel or T.dropUnsel
		r.btn.TextColor3 = sel and T.text or (got and T.muted or T.text)
		r.btn.Font = sel and FONT_B or FONT
	end

	local function buildRows()
		local cur = G7.data and tonumber(G7.data.Count) or nil
		if builtCount ~= nil and builtCount == cur and #rows > 0 then return end
		builtCount = cur
		for _, r in ipairs(rows) do r.btn:Destroy() end
		rows = {}
		local opts = { { id = 0, name = "Sem alvo (descobrir tudo)" } }
		local d = G7.data
		if d and type(d.Items) == "table" then
			local ids = {}
			for id, it in pairs(d.Items) do
				if type(id) == "number" and type(it) == "table" and not (d.IsBase and d.IsBase[id]) then
					if (G7.foundSet and G7.foundSet[id]) or (G7.byResult and G7.byResult[id] ~= nil) then
						ids[#ids + 1] = id
					end
				end
			end
			table.sort(ids, function(x, y)
				local nx = string.lower(tostring(d.Items[x].n or ""))
				local ny = string.lower(tostring(d.Items[y].n or ""))
				if nx ~= ny then return nx < ny end
				return x < y
			end)
			for _, id in ipairs(ids) do
				opts[#opts + 1] = { id = id, name = tostring(d.Items[id].n or ("#" .. id)) }
			end
		end
		for i, o in ipairs(opts) do
			local btn = new("TextButton", {
				Parent           = list,
				Size             = UDim2.new(1, 0, 0, ITEM_H),
				BackgroundColor3 = T.dropUnsel,
				BorderSizePixel  = 0,
				Text             = o.name,
				Font             = FONT,
				TextSize         = 13,
				TextColor3       = T.text,
				TextXAlignment   = Enum.TextXAlignment.Left,
				AutoButtonColor  = false,
				LayoutOrder      = i,
				ZIndex           = 43,
			})
			corner(btn, 5)
			new("UIPadding", { Parent = btn, PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) })
			local entry = { id = o.id, name = o.name, lname = string.lower(o.name), btn = btn }
			rows[#rows + 1] = entry
			styleRow(entry)
			btn.MouseButton1Click:Connect(function()
				if not overlay.Visible then return end
				Config.AutoMake.Target = entry.id
				G7.plan = nil
				targetValue.Text = targetText()
				for _, r in ipairs(rows) do styleRow(r) end
				overlay.Visible = false
			end)
		end
	end

	local function filterRows()
		local q = string.lower(tostring(search.Text or ""))
		q = string.match(q, "^%s*(.-)%s*$") or q
		local order = 0
		for _, r in ipairs(rows) do
			local show = (q == "") or (r.id > 0 and string.find(r.lname, q, 1, true) ~= nil)
			r.btn.Visible = show
			if show then
				order = order + 1
				r.btn.LayoutOrder = order
			end
		end
	end

	search:GetPropertyChangedSignal("Text"):Connect(filterRows)

	local function openPicker()
		pcall(G7.ensure)
		buildRows()
		for _, r in ipairs(rows) do styleRow(r) end
		targetValue.Text = targetText()
		search.Text = ""
		filterRows()
		overlay.Visible = true
	end

	targetRow.MouseButton1Click:Connect(openPicker)
	closeBtn.MouseButton1Click:Connect(function() overlay.Visible = false end)
	-- toque fora do painel fecha
	overlay.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			overlay.Visible = false
		end
	end)
end)()

-- Jogo 8 (luta + craft): aba Combate (kill aura + hitbox) e aba Craft
;(function()
	if not IS_G8 then return end

	local function hint(page, text, h)
		return new("TextLabel", {
			Parent           = page,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 44),
			Text             = text,
			Font             = FONT,
			TextSize         = 11,
			TextColor3       = T.muted,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = true,
			LayoutOrder      = nextOrder(page),
		})
	end

	local function statLine(page, text, h, color)
		return new("TextLabel", {
			Parent           = page,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 16),
			Text             = text or "",
			Font             = FONT,
			TextSize         = 12,
			TextColor3       = color or T.text,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = (h or 16) > 20,
			LayoutOrder      = nextOrder(page),
		})
	end

	-- ── Combate ──
	local PageFight = newTab("Combate", "Combate")
	section(PageFight, "Kill aura")

	local auraToggle = toggle(PageFight, "Kill aura (M1 automático)", Config.G8Aura.Enabled == true, function(v)
		Config.G8Aura.Enabled = v
		pcall(G8.sync)
	end)

	slider(PageFight, "Alcance da aura", 6, 60, 1, math.clamp(tonumber(Config.G8Aura.Range) or 14, 6, 60), " st", function(v)
		Config.G8Aura.Range = v
	end)

	toggle(PageFight, "Auto-face (olhar pro alvo)", Config.G8Aura.Face == true, function(v)
		Config.G8Aura.Face = v
	end)

	toggle(PageFight, "Incluir jogadores (na arena)", Config.G8Aura.Players == true, function(v)
		Config.G8Aura.Players = v
	end)

	local auraStatus = statLine(PageFight, G8.kaStatus, 32)
	hint(PageFight, "M1 sozinho enquanto houver alvo válido no alcance (NPCs, dummies e jogadores na arena). O M1Hit leva todos os alvos do alcance; se o golpe local do jogo não achar ninguém, o hub manda o M1Hit com eles. hits = evento Hit confirmado pelo server (se ficar em 0 com alvo, o server recusou: abaixa o alcance; o Reach do M1 é 14). Funciona com a janela do hub aberta.", 64)

	section(PageFight, "Hitbox expander")

	local hitToggle = toggle(PageFight, "Expandir hitbox do M1", Config.G8Hit.Enabled == true, function(v)
		Config.G8Hit.Enabled = v
		pcall(G8.applyHitbox)
		pcall(G8.sync)
		if not v then pcall(G8.sayHit, "hitbox desligada") end
	end)

	slider(PageFight, "Tamanho da hitbox", 7, 60, 1, math.clamp(tonumber(Config.G8Hit.Size) or 12, 7, 60), " st", function(v)
		Config.G8Hit.Size = v
		pcall(G8.applyHitbox)
	end)

	slider(PageFight, "Offset (avanço)", 0, 30, 0.5, math.clamp(tonumber(Config.G8Hit.Offset) or 4, 0, 30), " st", function(v)
		Config.G8Hit.Offset = v
		pcall(G8.applyHitbox)
	end)

	local hitReach = statLine(PageFight, G8.hitReach, 16, T.muted)
	local hitStatus = statLine(PageFight, G8.hitStatus, 32)
	hint(PageFight, "Muda CombatConfig.M1.HitboxSize (cubo) e HitboxOffset na tabela que o CombatController usa E manda no seu M1Hit todos os alvos válidos dentro dessa mesma caixa (o loop do hitbox local do jogo dá break cedo e quase nunca retorna mais de 1; o hub completa o payload e, se o jogo não mandar M1Hit, manda sozinho depois do Startup). Sem precisar da kill aura ligada. O server ainda valida alcance (~14 st do Reach do M1) — acima disso os hits somem (olha o contador hits). Desligar restaura 7×7×7 e 3.5.", 76)

	-- ── Craft ──
	local PageCraft = newTab("Craft", "Craft")
	section(PageCraft, "Auto craft")

	local craftToggle = toggle(PageCraft, "Auto craft (melhor primeiro)", Config.G8Craft.Enabled == true, function(v)
		Config.G8Craft.Enabled = v
		if v then pcall(G8.craftStart) else pcall(G8.craftStop) end
	end)

	toggle(PageCraft, "Equipar no hotbar (top 3)", Config.G8Craft.Equip == true, function(v)
		Config.G8Craft.Equip = v
	end)

	slider(PageCraft, "Intervalo entre crafts", 1.2, 5, 0.1, math.clamp(tonumber(Config.G8Craft.Delay) or 1.6, 1.2, 5), " s", function(v)
		Config.G8Craft.Delay = v
	end)

	local bestBtn = new("TextButton", {
		Parent           = PageCraft,
		Size             = UDim2.new(1, 0, 0, ROW_H),
		BackgroundColor3 = T.elem,
		BorderSizePixel  = 0,
		Text             = "Craftar a melhor agora",
		Font             = FONT,
		TextSize         = 14,
		TextColor3       = T.text,
		AutoButtonColor  = false,
		LayoutOrder      = nextOrder(PageCraft),
	})
	corner(bestBtn, 7)
	strokeOf(bestBtn, T.elemStroke, 1)
	bestBtn.MouseEnter:Connect(function() tween(bestBtn, { BackgroundColor3 = T.elemHover }, EASE6) end)
	bestBtn.MouseLeave:Connect(function() tween(bestBtn, { BackgroundColor3 = T.elem }, EASE6) end)
	bestBtn.MouseButton1Click:Connect(function()
		pcall(G8.craftBest)
	end)

	local craftStatus = statLine(PageCraft, G8.craftStatus, 32)
	local craftNext = statLine(PageCraft, G8.craftNext, 32, T.muted)
	local craftLog = statLine(PageCraft, table.concat(G8.craftLog, "\n"), 58, T.muted)
	hint(PageCraft, "Lê owned_fundamentals e crafted_abilities do perfil (DataController). Craft não gasta fundamentais. Poder = dano por golpe + dano/cooldown + utilidade (cura, controle, área) pelos stats do AbilityConfig. Craft via RemoteFunction do BridgeKet (\"Crafting\", \"Craft\", id) com retry de slow_down (4x, 1.1s); SetLoadout (\"Crafting\", \"SetLoadout\", {3 slots}) e o hub mantém as 3 melhores.", 64)

	G8.ui = {
		auraToggle = auraToggle,
		auraStatus = auraStatus,
		hitToggle = hitToggle,
		hitReach = hitReach,
		hitStatus = hitStatus,
		craftToggle = craftToggle,
		craftStatus = craftStatus,
		craftNext = craftNext,
		craftLog = craftLog,
	}
	pcall(G8.pushUI)
	-- mantém a linha "próxima:" atualizada quando o perfil/fundamentais mudam
	task.spawn(function()
		while not closed do
			pcall(G8.refreshCraftUI)
			task.wait(3)
		end
	end)
end)()

-- Jogo 9 (adagas): aba Combate (auto attack + hitbox expander/ímã)
;(function()
	if not IS_G9 then return end

	local function hint(page, text, h)
		return new("TextLabel", {
			Parent           = page,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 44),
			Text             = text,
			Font             = FONT,
			TextSize         = 11,
			TextColor3       = T.muted,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = true,
			LayoutOrder      = nextOrder(page),
		})
	end

	local function statLine(page, text, h, color)
		return new("TextLabel", {
			Parent           = page,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 16),
			Text             = text or "",
			Font             = FONT,
			TextSize         = 12,
			TextColor3       = color or T.text,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = (h or 16) > 20,
			LayoutOrder      = nextOrder(page),
		})
	end

	local PageFight = newTab("Combate", "Combate")

	-- ── Auto attack ──
	section(PageFight, "Auto attack")

	local attackToggle = toggle(PageFight, "Auto attack (arremesso automático)", Config.G9Attack.Enabled == true, function(v)
		Config.G9Attack.Enabled = v
		if not v then
			G9.tpPending = false
			G9.aimTarget = nil
		end
		pcall(G9.sync)
	end)

	slider(PageFight, "Alcance", 30, 500, 10, math.clamp(tonumber(Config.G9Attack.Range) or 300, 30, 500), " st", function(v)
		Config.G9Attack.Range = v
	end)

	slider(PageFight, "FOV (em volta da mira)", 5, 180, 5, math.clamp(tonumber(Config.G9Attack.FOV) or 60, 5, 180), " °", function(v)
		Config.G9Attack.FOV = v
	end)

	slider(PageFight, "Intervalo entre arremessos", 0.75, 2, 0.05, math.clamp(tonumber(Config.G9Attack.Interval) or 0.8, 0.75, 2), " s", function(v)
		Config.G9Attack.Interval = v
	end)

	toggle(PageFight, "Checar parede (LOS)", Config.G9Attack.Wall ~= false, function(v)
		Config.G9Attack.Wall = v
	end)

	toggle(PageFight, "Teleportar no alvo ao acertar (dano 40)", Config.G9Attack.Teleport ~= false, function(v)
		Config.G9Attack.Teleport = v
		if not v then G9.tpPending = false end
	end)

	local attackStatus = statLine(PageFight, G9.attackStatus, 34)
	hint(PageFight, "Pega o inimigo mais perto da mira dentro do FOV/alcance, ou qualquer um colado no jogador (≤ 30 st, pro combo depois do teleporte) — jogadores e bots da mesma partida/treino, respeitando time, DownAt/Eliminated/PhaseUntil e imunidade — e chama o _G.DaggerTriggerThrowOnly do jogo a cada intervalo (respeita cooldown 0.725s, cancela adaga voadora/grudada antes). No hook do DaggerThrowEvent o payload é reescrito pra mirar no alvo: origin na linha da câmera, aim apontando pra parte, part/pos saem de um Spherecast no alvo com o raio original (igual o targetSpherecast), land/landPart de um Raycast só no cenário e sg = hash do model (a câmera nem se mexe). hits = DaggerStickEvent \"hit\" confirmado pelo server; falhas = \"claimfail\". Com teleporte ligado, no acerto chama _G.DaggerTriggerTeleport quando a trava do jogo expira (40 de dano quando grudou em jogador). Se falhas subir e hits ficar em 0, diminui FOV/alcance.", 136)

	-- ── Hitbox expander ──
	section(PageFight, "Hitbox expander")

	local hitToggle = toggle(PageFight, "Hitbox expander (ímã de arremesso)", Config.G9Hit.Enabled == true, function(v)
		Config.G9Hit.Enabled = v
		pcall(G9.applyHitConfig)
		pcall(G9.sync)
	end)

	slider(PageFight, "Raio do ímã", 1, 60, 1, math.clamp(tonumber(Config.G9Hit.Radius) or 12, 1, 60), " st", function(v)
		Config.G9Hit.Radius = v
		pcall(G9.applyHitConfig)
	end)

	toggle(PageFight, "Ignorar paredes", Config.G9Hit.IgnoreWalls == true, function(v)
		Config.G9Hit.IgnoreWalls = v
	end)

	local hitStatus = statLine(PageFight, G9.hitStatus, 32)
	hint(PageFight, "Tudo que estiver dentro do raio (em studs, medido perpendicular à linha da câmera, até 500 st) vira alvo: o arremesso é redirecionado pro mais perto e o claim aponta pra ele (origin/aim/part/pos/land/sg iguais ao predictThrow), mesmo com a mira longe. Também muta o Config do jogo (hitRadiusFor/crowHitRadiusFor = raio, ASSIST_STRENGTH 1, ASSIST_MAX_MISS = raio, ASSIST_RANGE 500, ASSIST_LOS off, PC_MUL 1) pro predictThrow/aim assist locais. Serve pro arremesso manual também. \"Ignorar paredes\" deixa o ímã pegar gente atrás de parede — se o server recusar, o contador de falhas sobe. Desligar restaura o Config original.", 100)

	G9.ui = {
		attackToggle = attackToggle,
		attackStatus = attackStatus,
		hitToggle = hitToggle,
		hitStatus = hitStatus,
	}
	pcall(G9.refreshStatus)
end)()

if IS_G3 then
	local PageSkins = newTab("Skins", "Skins")

	section(PageSkins, "Skin changer")

	-- Nada de dropdown/acordeao aqui: a lista passa de 50 skins e o acordeao
	-- dentro da pagina rolavel travava o toque no mobile. Cada slot e uma
	-- linha que abre um seletor fixo (overlay) FORA do ScrollingFrame da
	-- pagina. Clicar numa opcao so grava Config.Skin, muda o label e fecha o
	-- overlay — ZERO chamada no jogo dentro de callback de UI. O onFrame
	-- aplica/restaura a skin no proximo frame, protegido por pcall.
	toggle(PageSkins, "Ativar skin changer", Config.Skin.Enabled, function(v)
		Config.Skin.Enabled = v
	end)

	local function skinPick(slot)
		return function(opt)
			Config.Skin[slot] = (opt ~= nil and opt ~= "Original") and opt or nil
		end
	end

	local function skinRow(slot, title)
		local row = new("TextButton", {
			Parent           = PageSkins,
			Size             = UDim2.new(1, 0, 0, ROW_H),
			BackgroundColor3 = T.elem,
			BorderSizePixel  = 0,
			Text             = "",
			AutoButtonColor  = false,
			LayoutOrder      = nextOrder(PageSkins),
		})
		corner(row, 7)
		strokeOf(row, T.elemStroke, 1)

		new("TextLabel", {
			Parent           = row,
			BackgroundTransparency = 1,
			Position         = UDim2.new(0, 12, 0, 0),
			Size             = UDim2.new(1, -140, 1, 0),
			Text             = title,
			Font             = FONT,
			TextSize         = 14,
			TextColor3       = T.text,
			TextXAlignment   = Enum.TextXAlignment.Left,
		})

		local valueLabel = new("TextLabel", {
			Parent           = row,
			BackgroundTransparency = 1,
			Position         = UDim2.new(1, -12, 0, 0),
			AnchorPoint      = Vector2.new(1, 0),
			Size             = UDim2.new(0, 112, 1, 0),
			Text             = Config.Skin[slot] or "Original",
			Font             = FONT,
			TextSize         = 13,
			TextColor3       = T.muted,
			TextXAlignment   = Enum.TextXAlignment.Right,
			TextTruncate     = Enum.TextTruncate.AtEnd,
		})

		-- overlay modal (filho direto do Main, fora do ScrollingFrame)
		local overlay = new("Frame", {
			Name                   = "SkinPicker_" .. slot,
			Parent                 = Main,
			BackgroundColor3       = Color3.fromRGB(0, 0, 0),
			BackgroundTransparency = 0.5,
			BorderSizePixel        = 0,
			Size                   = UDim2.new(1, 0, 1, 0),
			Visible                = false,
			ZIndex                 = 40,
			Active                 = true,
		})

		local panel = new("Frame", {
			Parent           = overlay,
			BackgroundColor3 = T.bg,
			BorderSizePixel  = 0,
			AnchorPoint      = Vector2.new(0.5, 0.5),
			Position         = UDim2.new(0.5, 0, 0.5, 0),
			Size             = UDim2.new(1, -36, 1, -84),
			ClipsDescendants = true,
			Active           = true,
			ZIndex           = 41,
		})
		corner(panel, 10)
		strokeOf(panel, T.elemStroke, 1)

		new("TextLabel", {
			Parent           = panel,
			BackgroundTransparency = 1,
			Position         = UDim2.new(0, 12, 0, 0),
			Size             = UDim2.new(1, -80, 0, 34),
			Text             = title,
			Font             = FONT_B,
			TextSize         = 14,
			TextColor3       = T.text,
			TextXAlignment   = Enum.TextXAlignment.Left,
			ZIndex           = 42,
		})

		local closeBtn = new("TextButton", {
			Parent           = panel,
			BackgroundColor3 = T.elem,
			BorderSizePixel  = 0,
			Position         = UDim2.new(1, -40, 0, 5),
			Size             = UDim2.new(0, 30, 0, 24),
			Text             = "x",
			Font             = FONT_B,
			TextSize         = 14,
			TextColor3       = T.muted,
			AutoButtonColor  = false,
			ZIndex           = 43,
		})
		corner(closeBtn, 6)

		local list = new("ScrollingFrame", {
			Parent                 = panel,
			BackgroundTransparency = 1,
			BorderSizePixel        = 0,
			Position               = UDim2.new(0, 5, 0, 36),
			Size                   = UDim2.new(1, -10, 1, -42),
			CanvasSize             = UDim2.new(0, 0, 0, 0),
			ScrollBarThickness     = 3,
			ScrollBarImageColor3   = Color3.fromRGB(70, 70, 70),
			ScrollingDirection     = Enum.ScrollingDirection.Y,
			ElasticBehavior        = Enum.ElasticBehavior.Never,
			ClipsDescendants       = true,
			Active                 = true,
			ZIndex                 = 42,
		})

		local ITEM_H = 32
		local GAP    = 4
		local PAD    = 4
		local pick   = skinPick(slot)

		local function closePicker()
			overlay.Visible = false
		end

		local function openPicker()
			-- opcoes recalculadas na abertura (StoreConfig/atributo atuais)
			local options = g3SkinOptions(slot)
			local chosen  = Config.Skin[slot]
			if chosen == nil then chosen = "Original" end

			for _, c in ipairs(list:GetChildren()) do
				c:Destroy()
			end

			for i, opt in ipairs(options) do
				local sel = (opt == chosen)
				local item = new("TextButton", {
					Parent           = list,
					Position         = UDim2.new(0, PAD, 0, PAD + (i - 1) * (ITEM_H + GAP)),
					Size             = UDim2.new(1, -(PAD * 2), 0, ITEM_H),
					BackgroundColor3 = sel and T.dropSel or T.dropUnsel,
					BorderSizePixel  = 0,
					Text             = opt,
					Font             = FONT,
					TextSize         = 13,
					TextColor3       = sel and T.text or T.muted,
					TextXAlignment   = Enum.TextXAlignment.Left,
					AutoButtonColor  = false,
					ZIndex           = 43,
				})
				corner(item, 5)
				new("UIPadding", { Parent = item, PaddingLeft = UDim.new(0, 10) })
				item.MouseButton1Click:Connect(function()
					if not overlay.Visible then return end
					-- so Config + label + fechar: NENHUMA chamada no jogo aqui
					pick(opt)
					valueLabel.Text = opt
					closePicker()
				end)
			end

			list.CanvasSize = UDim2.new(0, 0, 0, PAD * 2 + #options * ITEM_H + math.max(#options - 1, 0) * GAP)
			overlay.Visible = true
		end

		row.MouseButton1Click:Connect(openPicker)
		closeBtn.MouseButton1Click:Connect(closePicker)
		-- toque fora do painel fecha
		overlay.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch then
				closePicker()
			end
		end)
	end

	skinRow("Main", "Skin Main")
	skinRow("Knife", "Skin Knife")
end

-- Jogo 10 (futebol 1v1): aba Futebol — auto save, mostrar alcance
-- (ReachDebug), ESP trajetória, auto shoot e auto curve.
-- Criada antes da aba ESP (fica em primeiro).
;(function()
	if not NYX_IS_G10 then return end
	local G10 = rawget(_G, "__NyxG10")

	local PageBall = newTab("Futebol", "Futebol")

	-- ── Auto save ──
	section(PageBall, "Auto save")

	toggle(PageBall, "Auto save (defende sozinho)", Config.G10Save.Enabled == true, function(v)
		Config.G10Save.Enabled = v
		if not v and G10 then G10.savedId = nil end
	end)

	toggle(PageBall, "Prever chute no windup (antes do release)", Config.G10Save.Windup == true, function(v)
		Config.G10Save.Windup = v
	end)

	-- ── Mostrar alcance ──
	section(PageBall, "Mostrar alcance (ReachDebug do jogo)")

	toggle(PageBall, "Mostrar alcance do goleiro", Config.G10Reach.Show == true, function(v)
		Config.G10Reach.Show = v
		if G10 and G10.syncReach then pcall(G10.syncReach) end
	end)

	-- ── ESP trajetória ──
	section(PageBall, "ESP trajetória")

	toggle(PageBall, "ESP trajetória (linha + alvo do chute)", Config.G10Traj.Enabled ~= false, function(v)
		Config.G10Traj.Enabled = v
	end)

	-- ── Auto shoot ──
	section(PageBall, "Auto shoot")

	toggle(PageBall, "Auto shoot (chuta no canto livre)", Config.G10Shoot.Enabled == true, function(v)
		Config.G10Shoot.Enabled = v
		if not v and G10 then G10.shootStage = nil end
	end)

	slider(PageBall, "Espera antes de chutar", 0, 1.5, 0.05, math.clamp(tonumber(Config.G10Shoot.Delay) or 0.25, 0, 1.5), " s", function(v)
		Config.G10Shoot.Delay = v
	end)

	slider(PageBall, "Margem da trave/travessão", 0.3, 3, 0.1, math.clamp(tonumber(Config.G10Shoot.Margin) or 0.8, 0.3, 3), " st", function(v)
		Config.G10Shoot.Margin = v
	end)

	toggle(PageBall, "Desviar no último instante (nudge)", Config.G10Shoot.Swerve ~= false, function(v)
		Config.G10Shoot.Swerve = v
	end)

	-- ── Auto curve ──
	section(PageBall, "Auto curve")

	toggle(PageBall, "Auto curve (curva no chute manual)", Config.G10Curve.Enabled == true, function(v)
		Config.G10Curve.Enabled = v
		if not v and G10 then
			G10.curveKey, G10.curveCur = nil, nil
			G10.curvePlan, G10.curveLast = nil, nil
			if G10.curveLocalRestore then pcall(G10.curveLocalRestore) end
		end
	end)

	slider(PageBall, "Força do chute (menos = mais curva)", 25, 100, 5, math.clamp(tonumber(Config.G10Curve.Power) or 100, 25, 100), " %", function(v)
		Config.G10Curve.Power = v
	end)

	-- diagnóstico curto do auto curve: api/rec/nx/rel/bx/fx/plano/pow
	local curveDiag = new("TextLabel", {
		Parent                = PageBall,
		BackgroundTransparency = 1,
		Size                  = UDim2.new(1, 0, 0, 16),
		Text                  = "",
		Font                  = FONT,
		TextSize              = 11,
		TextColor3            = T.muted,
		TextXAlignment        = Enum.TextXAlignment.Left,
		LayoutOrder           = nextOrder(PageBall),
	})
	task.spawn(function()
		while curveDiag.Parent do
			local g = rawget(_G, "__NyxG10")
			local txt = ""
			if g and g.curveDiagText and Config.G10Curve and Config.G10Curve.Enabled == true then
				local ok, s = pcall(g.curveDiagText)
				if ok and type(s) == "string" then txt = s end
			end
			if curveDiag.Text ~= txt then curveDiag.Text = txt end
			task.wait(0.1)
		end
	end)

	-- ── Só contra bot ──
	section(PageBall, "Só contra bot (partida real 1v1)")

	toggle(PageBall, "Auto-fila 1v1 e pula humano no loading", Config.G10Bot.Enabled == true, function(v)
		Config.G10Bot.Enabled = v
		if not v and G10 then G10.botKey, G10.botAt, G10.botWait = nil, -10, 0 end
	end)
end)()

-- Jogo 11 (Exam Anomalies): aba Anomalias — ESP anomalias (aluno com
-- atributo Anomaly no SeatAnchor) e auto run do RedEye (desvia, pula,
-- abaixa e empurra a mao sozinho). Criada antes da aba ESP (fica em primeiro).
;(function()
	if not NYX_IS_G11 then return end
	local G11 = rawget(_G, "__NyxG11")

	local PageAnom = newTab("Anomalias", "Anomalias")

	-- ── ESP anomalias ──
	section(PageAnom, "ESP anomalias")

	toggle(PageAnom, "ESP anomalias (contorno no aluno anomalo)", Config.G11Anom.Enabled == true, function(v)
		Config.G11Anom.Enabled = v
		if not v and G11 and G11.clearEsp then pcall(G11.clearEsp) end
	end)

	-- linha unica de status do scan (so aparece com o ESP ligado; some quando
	-- desliga). Mostra quantas anomalias achou ou onde o scan parou.
	local espStat = new("TextLabel", {
		Parent = PageAnom,
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 16),
		Text = "",
		Font = FONT,
		TextSize = 11,
		TextColor3 = T.muted,
		TextXAlignment = Enum.TextXAlignment.Left,
		Visible = false,
		LayoutOrder = nextOrder(PageAnom),
	})
	task.spawn(function()
		while espStat.Parent do
			local e = Config.ESP
			local on = (Config.G11Anom and Config.G11Anom.Enabled == true)
				or (e and (e.Highlight == true or e.Box == true or e.Tracer == true))
			local g = rawget(_G, "__NyxG11")
			local txt = ""
			if on and g and type(g.espStatus) == "string" then txt = g.espStatus end
			if espStat.Visible ~= on then espStat.Visible = on end
			if espStat.Text ~= txt then espStat.Text = txt end
			task.wait(0.4)
		end
	end)

	-- ── Auto run ──
	section(PageAnom, "Auto run (corrida do bicho)")

	toggle(PageAnom, "Auto run (desvia, pula e abaixa sozinho)", Config.G11Run.Enabled == true, function(v)
		Config.G11Run.Enabled = v
	end)
end)()

-- Jogo 12 (arena de luta): aba Luta — auto attack, auto dodge, auto block
-- (parry), hitbox expander e status.
;(function()
	if not NYX_IS_G12 then return end

	local PageLuta = newTab("Luta", "Luta")

	local function hint(text, h)
		return new("TextLabel", {
			Parent           = PageLuta,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 40),
			Text             = text,
			Font             = FONT,
			TextSize         = 11,
			TextColor3       = T.muted,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = true,
			LayoutOrder      = nextOrder(PageLuta),
		})
	end

	section(PageLuta, "Auto attack")

	toggle(PageLuta, "Auto attack (extremamente OP)", Config.G12Attack.Enabled == true, function(v)
		Config.G12Attack.Enabled = v
	end)

	slider(PageLuta, "Alcance do alvo", 5, 500, 5, math.clamp(tonumber(Config.G12Attack.Range) or 60, 5, 500), " st", function(v)
		Config.G12Attack.Range = v
	end)

	dropdown(PageLuta, "Tipo de ataque", { "Light", "Heavy" }, (Config.G12Attack.Mode == "Heavy") and "Heavy" or "Light", function(v)
		Config.G12Attack.Mode = v
	end)

	toggle(PageLuta, "Usar ultimate quando pronto", Config.G12Attack.Ultimate ~= false, function(v)
		Config.G12Attack.Ultimate = v
	end)

	toggle(PageLuta, "Auto-face (olhar pro alvo)", Config.G12Attack.Face ~= false, function(v)
		Config.G12Attack.Face = v
	end)

	toggle(PageLuta, "Mover/pular livremente com auto attack", Config.G12Attack.FreeMove ~= false, function(v)
		Config.G12Attack.FreeMove = v
	end)

	toggle(PageLuta, "Critical strike automatico", Config.G12Attack.Crit ~= false, function(v)
		Config.G12Attack.Crit = v
	end)
	toggle(PageLuta, "Usar branch (segurar ataque)", Config.G12Attack.Branch ~= false, function(v)
		Config.G12Attack.Branch = v
	end)
	new("TextLabel", {
		Parent           = PageLuta,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 16),
		Text             = "crit: dispara CriticalStrike quando o jogo oferece | branch: HoldBasicAttack no timing",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		LayoutOrder      = nextOrder(PageLuta),
	})
	hint("Ataca sozinho com o ActionManager do jogo (Leve ou Pesado; ultimate quando o medidor enche). O combo, a confirmacao do server e a animacao sao os do proprio jogo — so chama TryQueueBasicAttack no tick. Funciona com o hitbox expander ligado.", 56)

	section(PageLuta, "Auto dodge")

	toggle(PageLuta, "Auto dodge (todo impacto vira Dodge)", Config.G12Dodge.Enabled == true, function(v)
		Config.G12Dodge.Enabled = v
		if not v then
			local g = rawget(_G, "__NyxG12")
			if g and g.dodgeHeld and g.handler then
				pcall(function() g.handler.IsDodging = g.dodgePrev end)
				g.dodgeHeld = false
			end
		end
	end)

	slider(PageLuta, "Janela do dodge", 0.15, 1.0, 0.05, math.clamp(tonumber(Config.G12Dodge.Window) or 0.35, 0.15, 1.0), " s", function(v)
		Config.G12Dodge.Window = v
	end)

	hint("Escuta o Update.RegisterImpact (o aviso de golpe que o server manda pro teu cliente) e liga IsDodging + manda Request.StartDodge antes da resolucao do proprio jogo — o golpe cai como Dodge (se o ataque nao for undodgeable).", 48)

	section(PageLuta, "Auto block (parry)")

	toggle(PageLuta, "Auto block (parry automatico)", Config.G12Block.Enabled == true, function(v)
		Config.G12Block.Enabled = v
		if not v then
			local g = rawget(_G, "__NyxG12")
			if g and g.blockHeld and g.handler then
				pcall(function()
					g.handler.IsBlocking = g.blockPrevB
					g.handler.IsParrying = g.blockPrevP
				end)
				if g.rem and g.rem.releaseBlock then pcall(function() g.rem.releaseBlock:FireServer() end) end
				g.blockHeld = false
			end
		end
	end)

	toggle(PageLuta, "Parry junto do block (IsParrying)", Config.G12Block.Parry ~= false, function(v)
		Config.G12Block.Parry = v
	end)

	slider(PageLuta, "Janela do block", 0.15, 1.0, 0.05, math.clamp(tonumber(Config.G12Block.Window) or 0.4, 0.15, 1.0), " s", function(v)
		Config.G12Block.Window = v
	end)

	hint("No mesmo aviso de golpe liga IsBlocking/IsParrying e manda StartBlock (blockStrength 1) antes da resolucao: Parry se o golpe permitir parry, Block se for unparryable mas blockable. Solta sozinho (ReleaseBlock) depois da janela.", 52)

	section(PageLuta, "Hitbox expander")

	toggle(PageLuta, "Hitbox expander (no impacto)", Config.G12Hit.Enabled == true, function(v)
		Config.G12Hit.Enabled = v
		if not v then
			local g = rawget(_G, "__NyxG12")
			if g then
				g.hitCf = nil
				g.hitCfById = {}
			end
		end
	end)

	slider(PageLuta, "Alcance do hitbox", 5, 500, 5, math.clamp(tonumber(Config.G12Hit.Range) or 80, 5, 500), " st", function(v)
		Config.G12Hit.Range = v
	end)

	hint("No RequestHitboxOnImpact (a resposta de CFrame que o server pede no impacto) troca o CFrame por um que poe o hitboxCFrame do teu ataque em cima do alvo, mantendo o token do server. O hitbox acerta em qualquer distancia/angulo, mesmo em ataque manual; o auto attack escolhe o alvo mais perto dentro do alcance.", 56)

	local status = new("TextLabel", {
		Parent           = PageLuta,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 32),
		Text             = "",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextYAlignment   = Enum.TextYAlignment.Top,
		TextWrapped      = true,
		LayoutOrder      = nextOrder(PageLuta),
	})
	task.spawn(function()
		while status.Parent do
			local g = rawget(_G, "__NyxG12")
			local txt = ""
			if g then
				local c = g.cnt or {}
				local t = g.target
				local tn = (t and t.model) and t.model.Name or "-"
				txt = string.format("alvo %s | atk %d | crit %d | parry %d | block %d | dodge %d | hit %d",
					tostring(tn), g.nAtk or 0, g.nCrit or 0, c.Parry or 0, c.Block or 0, c.Dodge or 0, c.GetHit or 0)
				if g.status and g.status ~= "" then txt = txt .. " | " .. g.status end
			end
			if status.Text ~= txt then status.Text = txt end
			task.wait(0.25)
		end
	end)
end)()

-- Jogo 13 (FootballShot): aba Futebol — auto chute com curva, auto
-- defesa do goleiro, ESP da trajetoria da bola e status.
;(function()
	if not NYX_IS_G13 then return end

	local PageFut = newTab("Futebol13", "Futebol")

	local function hint(text, h)
		return new("TextLabel", {
			Parent           = PageFut,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 40),
			Text             = text,
			Font             = FONT,
			TextSize         = 11,
			TextColor3       = T.muted,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = true,
			LayoutOrder      = nextOrder(PageFut),
		})
	end

	section(PageFut, "Auto chute (com curva)")

	toggle(PageFut, "Auto chute no canto longe do goleiro", Config.G13Shot.Enabled == true, function(v)
		Config.G13Shot.Enabled = v
	end)

	toggle(PageFut, "Curva maxima (engana o goleiro)", Config.G13Shot.Curve ~= false, function(v)
		Config.G13Shot.Curve = v
	end)

	dropdown(PageFut, "Lado do alvo", { "Longe do goleiro", "Esquerda", "Direita", "Alternado" }, (function()
		local m = Config.G13Shot.Aim
		if m == "Left" then return "Esquerda" end
		if m == "Right" then return "Direita" end
		if m == "Alt" then return "Alternado" end
		return "Longe do goleiro"
	end)(), function(v)
		if v == "Esquerda" then Config.G13Shot.Aim = "Left"
		elseif v == "Direita" then Config.G13Shot.Aim = "Right"
		elseif v == "Alternado" then Config.G13Shot.Aim = "Alt"
		else Config.G13Shot.Aim = "Far" end
	end)

	dropdown(PageFut, "Altura do alvo", { "Baixo", "Meio", "Alto" }, (function()
		local m = Config.G13Shot.Height
		if m == "Mid" then return "Meio" end
		if m == "High" then return "Alto" end
		return "Baixo"
	end)(), function(v)
		if v == "Meio" then Config.G13Shot.Height = "Mid"
		elseif v == "Alto" then Config.G13Shot.Height = "High"
		else Config.G13Shot.Height = "Low" end
	end)

	slider(PageFut, "Forca do chute", 50, 100, 5, math.clamp(tonumber(Config.G13Shot.Power) or 100, 50, 100), " %", function(v)
		Config.G13Shot.Power = v
	end)

	toggle(PageFut, "Esperar o goleiro sair do centro", Config.G13Shot.Wait ~= false, function(v)
		Config.G13Shot.Wait = v
	end)

	slider(PageFut, "Espera maxima", 0, 12, 1, math.clamp(tonumber(Config.G13Shot.WaitMax) or 4, 0, 12), " s", function(v)
		Config.G13Shot.WaitMax = v
	end)

	hint("Monta um swipe sintetico (60Hz, arco lateral) que o ShotMath.Analyze le como forca cheia + curveInput +-1 e manda RequestShot com o alvo no canto oposto ao goleiro. A curva joga a bola pro lado do goleiro e dobra pro canto. O AimOffset e medido do ShotState e descontado no chute seguinte.", 52)

	section(PageFut, "Auto defesa (goleiro)")

	toggle(PageFut, "Auto defesa (goleiro)", Config.G13Defense.Enabled == true, function(v)
		Config.G13Defense.Enabled = v
	end)

	slider(PageFut, "Antecedencia da dive", 0, 20, 1, math.clamp(math.floor(((tonumber(Config.G13Defense.Lead) or 0.05) * 100) + 0.5), 0, 20), " cs", function(v)
		Config.G13Defense.Lead = v / 100
	end)

	hint("Le o Shot do ShotState, calcula onde a bola cruza o plano do goleiro (ShotMath.Position) e escolhe direcao + forca da dive pra chegar exatamente nesse ponto no instante do cruzamento. Manda RequestDive com Drag e ReleasedAt.", 46)

	section(PageFut, "ESP trajetoria da bola")

	toggle(PageFut, "ESP trajetoria (prevista)", Config.G13Traj.Enabled == true, function(v)
		Config.G13Traj.Enabled = v
	end)

	toggle(PageFut, "Marcador do alvo", Config.G13Traj.Mark ~= false, function(v)
		Config.G13Traj.Mark = v
	end)

	hint("Desenha a trajetoria prevista da bola (ShotMath.Position) com o ponto onde ela cruza o plano do goleiro. Azul = teu chute, laranja = chute do adversario.", 32)

	local status = new("TextLabel", {
		Parent           = PageFut,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 32),
		Text             = "",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextYAlignment   = Enum.TextYAlignment.Top,
		TextWrapped      = true,
		LayoutOrder      = nextOrder(PageFut),
	})
	task.spawn(function()
		while status.Parent do
			local g = rawget(_G, "__NyxG13")
			local txt = ""
			if g then
				local st = g.state
				if st then
					txt = string.format("%s | %s | chutes %d | dives %d | defesas %d",
						tostring(st.Role or "-"), tostring(st.Phase or "-"),
						g.nShots or 0, g.nDives or 0, g.nSaves or 0)
				else
					txt = "aguardando estado da partida..."
				end
				if g.note and g.note ~= "" then txt = txt .. " | " .. g.note end
			end
			if status.Text ~= txt then status.Text = txt end
			task.wait(0.25)
		end
	end)
end)()

-- Jogo 14 (Timebomb Duels): aba Timebomb — hitbox expander local
-- (membros R6 + Handle da bomba dos outros jogadores), contorno opcional
-- e status.
;(function()
	if not NYX_IS_G14 then return end

	local PageTB = newTab("Timebomb14", "Timebomb")

	local function hint(text, h)
		return new("TextLabel", {
			Parent           = PageTB,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 40),
			Text             = text,
			Font             = FONT,
			TextSize         = 11,
			TextColor3       = T.muted,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = true,
			LayoutOrder      = nextOrder(PageTB),
		})
	end

	local function scaleNow()
		local s = tonumber(Config.G14Hit.Scale) or 6
		s = math.floor(s + 0.5)
		if s < 2 then s = 2 elseif s > 15 then s = 15 end
		return s
	end

	local function reachRangeNow()
		local r = tonumber(Config.G14Hit.ReachRange) or 10
		r = math.floor(r + 0.5)
		if r < 3 then r = 3 elseif r > 30 then r = 30 end
		return r
	end

	section(PageTB, "Hitbox expander")

	toggle(PageTB, "Ativar hitbox expander", Config.G14Hit.Enabled == true, function(v)
		Config.G14Hit.Enabled = v
	end)

	slider(PageTB, "Tamanho da hitbox", 2, 15, 1, scaleNow(), "x", function(v)
		Config.G14Hit.Scale = math.floor(v + 0.5)
	end)

	toggle(PageTB, "Incluir dummies de treino", Config.G14Hit.Dummies ~= false, function(v)
		Config.G14Hit.Dummies = v
	end)

	toggle(PageTB, "Contorno nas hitboxes", Config.G14Hit.Outline == true, function(v)
		Config.G14Hit.Outline = v
	end)

	toggle(PageTB, "Hitbox da bomba (alcance real)", Config.G14Hit.Reach ~= false, function(v)
		Config.G14Hit.Reach = v
	end)

	slider(PageTB, "Alcance da hitbox da bomba", 3, 30, 1, reachRangeNow(), " studs", function(v)
		Config.G14Hit.ReachRange = math.floor(v + 0.5)
	end)

	hint("Expande no teu cliente as mesmas partes que o jogo reconhece como hitbox: membros R6 (Humanoid:GetLimb) e o Handle da bomba. O hitbox e um clone invisivel maior, sem colisao, soldado na parte original: a original (aparencia, colisao, toque) nao e tocada, entao nao vira parede invisivel. A expansao e local: nao replica pro servidor (o passe da bomba e validado la).", 76)

	hint("Hitbox da bomba: o passe e validado no servidor e o cliente nao tem remote de passe; o que o cliente manda de posicao e o CharacterReplicator.UpdateCFrame (60Hz, HRP.CFrame). Com a bomba na mao e um inimigo (ou dummy) dentro do alcance, o payload desse pacote sai com o CFrame do alvo e o servidor registra o contato. Teu personagem nao se move no teu cliente. Sem alvo no alcance os pacotes voltam ao normal.", 84)

	section(PageTB, "ESP (so na partida / inimigos)")

	toggle(PageTB, "Ativar ESP de inimigos", Config.G14Esp.Enabled == true, function(v)
		Config.G14Esp.Enabled = v
	end)

	toggle(PageTB, "Box", Config.G14Esp.Box ~= false, function(v)
		Config.G14Esp.Box = v
	end)

	toggle(PageTB, "Tracer", Config.G14Esp.Tracer ~= false, function(v)
		Config.G14Esp.Tracer = v
	end)

	toggle(PageTB, "Highlight", Config.G14Esp.Highlight == true, function(v)
		Config.G14Esp.Highlight = v
	end)

	toggle(PageTB, "Nome + distancia", Config.G14Esp.Info ~= false, function(v)
		Config.G14Esp.Info = v
	end)

	hint("So aparece com voce na partida (Status InDuel/InFFA). No duelo marca o lado oposto da arena (Slots.Left/Right, so com Alive=true); no FFA marca os outros da mesma arena. Fora da partida nao marca ninguem. O box pula as partes escaladas pelo hitbox expander.", 56)

	local status = new("TextLabel", {
		Parent           = PageTB,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 32),
		Text             = "",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextYAlignment   = Enum.TextYAlignment.Top,
		TextWrapped      = true,
		LayoutOrder      = nextOrder(PageTB),
	})
	task.spawn(function()
		while status.Parent do
			local g = rawget(_G, "__NyxG14")
			local txt = ""
			if g then
				local c = Config.G14Hit
				local e = Config.G14Esp
				local parts = {}
				if c and c.Enabled == true then
					parts[#parts + 1] = string.format("hitbox %dx: %d", scaleNow(), g.tracked or 0)
					if c.Reach ~= false then
						parts[#parts + 1] = "bomba " .. tostring(g.reachOk or 0)
					else
						parts[#parts + 1] = "bomba off"
					end
				else
					parts[#parts + 1] = "hitbox desligado"
				end
				if e and e.Enabled == true then
					parts[#parts + 1] = "inimigos: " .. tostring(g.espCount or 0)
				else
					parts[#parts + 1] = "esp desligado"
				end
				txt = table.concat(parts, " | ")
				if g.note and g.note ~= "" then txt = txt .. " | " .. g.note end
			end
			if status.Text ~= txt then status.Text = txt end
			task.wait(0.25)
		end
	end)
end)()

-- Jogo 15 (placeId 90239676899561): aba Futebol — porte do KeeperDuel_RS
-- v11: auto chute (curva e forca maximas), auto defesa do goleiro, ESP da
-- trajetoria (Track/Pitch do jogo) e auto curva no chute manual.
;(function()
	if not NYX_IS_G15 then return end

	local PageFut2 = newTab("Futebol15", "Futebol")

	local function hint(text, h)
		return new("TextLabel", {
			Parent           = PageFut2,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 40),
			Text             = text,
			Font             = FONT,
			TextSize         = 11,
			TextColor3       = T.muted,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = true,
			LayoutOrder      = nextOrder(PageFut2),
		})
	end

	section(PageFut2, "Auto chute (curva + forca maximas)")

	toggle(PageFut2, "Auto chute", Config.G15Shot.Enabled == true, function(v)
		Config.G15Shot.Enabled = v
	end)

	toggle(PageFut2, "Auto curva no chute manual", Config.G15Shot.AutoCurve ~= false, function(v)
		Config.G15Shot.AutoCurve = v
	end)

	hint("Igual ao KeeperDuel_RS v11: dispara quando Match.isReady() no teu turno de chute (Swipe.synthesize no canto alternado, margem 0.45 do poste, altura 0.25..0.55, curva e forca 1.0) e manda ShotRequest com encodeShot. Auto curva reescreve o teu chute manual pelo hook do ShotRequest.FireServer com a mesma mira/curva maxima.", 56)

	section(PageFut2, "Auto defesa (goleiro)")

	toggle(PageFut2, "Auto defesa", Config.G15Defense.Enabled == true, function(v)
		Config.G15Defense.Enabled = v
	end)

	hint("No Match.WindowOpened abre a janela e tenta a cada frame ate Match.flight() ter crossing/tCross/kickAt; manda KeeperAim continuo (~60Hz, com rampa SpeedX/SpeedY) e DiveRequest com tk = tCross - (agora - kickAt) e diveKind do CfgKeeper.Classify.", 46)

	section(PageFut2, "ESP trajetoria da bola")

	toggle(PageFut2, "ESP trajetoria", Config.G15Traj.Enabled == true, function(v)
		Config.G15Traj.Enabled = v
	end)

	hint("Usa Match.shotFrames() + Track.sample + Pitch.toWorld (a mesma trajetoria que o jogo simula) em linhas de 4px magenta com bolinha amarela no fim. ScreenGui proprio acima da UI — nao usa Drawing/toDraw, entao nao desloca com o cutout.", 46)

	local status = new("TextLabel", {
		Parent           = PageFut2,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 32),
		Text             = "",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextYAlignment   = Enum.TextYAlignment.Top,
		TextWrapped      = true,
		LayoutOrder      = nextOrder(PageFut2),
	})
	task.spawn(function()
		while status.Parent do
			local g = rawget(_G, "__NyxG15")
			local txt = ""
			if g then
				txt = string.format("turno %s | %s | chutes %d | dives %d",
					tostring(g.turnId or "-"), tostring(g.role or "-"), g.nShots or 0, g.nDives or 0)
				if g.hookOn then
					txt = txt .. " | hook ok"
				else
					txt = txt .. " | SEM SUPORTE pro hook (auto curva manual)"
				end
				if g.note and g.note ~= "" then txt = txt .. " | " .. g.note end
			end
			if status.Text ~= txt then status.Text = txt end
			task.wait(0.25)
		end
	end)
end)()

-- Jogo 16 (placeId 136372246050123, STICK BATTLES): aba Stick — auto kill,
-- auto eat (EatHeads) e hitbox expander (reach no golpe).
;(function()
	if not NYX_IS_G16 then return end

	local PageStick = newTab("Stick", "Stick")

	local function hint(text, h)
		return new("TextLabel", {
			Parent           = PageStick,
			BackgroundTransparency = 1,
			Size             = UDim2.new(1, 0, 0, h or 40),
			Text             = text,
			Font             = FONT,
			TextSize         = 11,
			TextColor3       = T.muted,
			TextXAlignment   = Enum.TextXAlignment.Left,
			TextYAlignment   = Enum.TextYAlignment.Top,
			TextWrapped      = true,
			LayoutOrder      = nextOrder(PageStick),
		})
	end

	section(PageStick, "Auto kill")

	toggle(PageStick, "Auto kill (stick automatico)", Config.G16Kill.Enabled == true, function(v)
		Config.G16Kill.Enabled = v
	end)

	slider(PageStick, "Alcance do alvo", 5, 300, 5, math.clamp(tonumber(Config.G16Kill.Range) or 60, 5, 300), " st", function(v)
		Config.G16Kill.Range = v
	end)

	slider(PageStick, "Intervalo entre golpes", 0.05, 1.0, 0.05, math.clamp(tonumber(Config.G16Kill.Delay) or 0.2, 0.05, 1.0), " s", function(v)
		Config.G16Kill.Delay = v
	end)

	toggle(PageStick, "Seguir o alvo (MoveTo)", Config.G16Kill.Chase ~= false, function(v)
		Config.G16Kill.Chase = v
	end)

	toggle(PageStick, "Encarar o alvo", Config.G16Kill.Face ~= false, function(v)
		Config.G16Kill.Face = v
	end)

	hint("Equipa o Tool com tag Weapon do character/Backpack, encara o player vivo mais perto (ignora Invicible e morto), segue com Humanoid:MoveTo e chama tool:Activate() no intervalo (respeita tool.Enabled, CanAttack e o cooldown que o server manda em RE.ToolActivated). O Tool.Activated e replicado pelo engine pro server, que valida o acerto.", 62)

	section(PageStick, "Auto eat (EatHeads)")

	toggle(PageStick, "Auto eat (E)", Config.G16Eat.Enabled == true, function(v)
		Config.G16Eat.Enabled = v
	end)

	slider(PageStick, "Intervalo do eat", 0.1, 3.0, 0.1, math.clamp(tonumber(Config.G16Eat.Delay) or 0.5, 0.1, 3.0), " s", function(v)
		Config.G16Eat.Delay = v
	end)

	hint("Invoca o RF WeaponManager.RF.EatHeads no intervalo (o mesmo do E / botao EatHeads). O server decide se come a cabeca mais perto.", 34)

	section(PageStick, "Hitbox expander")

	toggle(PageStick, "Hitbox expander (reach no golpe)", Config.G16Hit.Enabled == true, function(v)
		Config.G16Hit.Enabled = v
	end)

	slider(PageStick, "Alcance do expander", 3, 40, 1, math.clamp(tonumber(Config.G16Hit.Reach) or 14, 3, 40), " st", function(v)
		Config.G16Hit.Reach = v
	end)

	hint("O acerto e validado no server pelo contato do stick/corpo. No golpe do auto kill, se o alvo esta entre ~3 e o alcance do expander, o personagem e posicionado encostado nele (2.2 studs, encarando) antes do tool:Activate() — o alcance efetivo do stab vira o slider. Se o server te puxar de volta (anti-teleporte), abaixa o alcance.", 62)

	local status = new("TextLabel", {
		Parent           = PageStick,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 32),
		Text             = "",
		Font             = FONT,
		TextSize         = 11,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		TextYAlignment   = Enum.TextYAlignment.Top,
		TextWrapped      = true,
		LayoutOrder      = nextOrder(PageStick),
	})
	task.spawn(function()
		while status.Parent do
			local g = rawget(_G, "__NyxG16")
			local txt = ""
			if g then
				local t = g.target
				local tn = (t ~= nil and t.plr ~= nil) and t.plr.Name or "-"
				txt = string.format("alvo %s | golpes %d | eat %d | reach %d",
					tostring(tn), g.nAtk or 0, g.nEat or 0, g.nReach or 0)
				if g.note and g.note ~= "" then txt = txt .. " | " .. g.note end
			end
			if status.Text ~= txt then status.Text = txt end
			task.wait(0.25)
		end
	end)
end)()

-- ESP sempre no hub: nos jogos com UI propria (G7/G8/G9) a aba ESP e
-- criada aqui (depois das abas do jogo, antes de Config).
;(function()
	if not (IS_G7 or IS_G8 or IS_G9 or NYX_IS_G10 or NYX_IS_G11) then return end

	local PageESP = newTab("ESP", "ESP")
	section(PageESP, "ESP")

	dropdown(PageESP, "ESP", { "Box", "Tracer", "Highlight" }, (function()
		local sel = {}
		if Config.ESP.Box then sel[#sel + 1] = "Box" end
		if Config.ESP.Tracer then sel[#sel + 1] = "Tracer" end
		if Config.ESP.Highlight then sel[#sel + 1] = "Highlight" end
		return sel
	end)(), function(sel)
		local set = {}
		for _, v in ipairs(sel) do set[v] = true end
		Config.ESP.Box = set.Box == true
		Config.ESP.Tracer = set.Tracer == true
		Config.ESP.Highlight = set.Highlight == true
	end, true)

	toggle(PageESP, "Team check", Config.ESP.TeamCheck, function(v)
		Config.ESP.TeamCheck = v
	end)
end)()

-- Config tab: salvar / apagar configuracoes
;(function()
	local PageConfig = newTab("Config", "Config")
	section(PageConfig, "Config")

	local C_OK    = Color3.fromRGB(0, 170, 90)
	local C_AMBER = Color3.fromRGB(180, 125, 30)
	local C_BAD   = Color3.fromRGB(190, 60, 60)

	local statusLabel = new("TextLabel", {
		Parent           = PageConfig,
		BackgroundTransparency = 1,
		Size             = UDim2.new(1, 0, 0, 18),
		Text             = "",
		Font             = FONT,
		TextSize         = 12,
		TextColor3       = T.muted,
		TextXAlignment   = Enum.TextXAlignment.Left,
		LayoutOrder      = nextOrder(PageConfig),
	})

	local flashToken = 0
	local function idleText()
		if CfgIO.hasFile() then
			statusLabel.Text = "Config deste jogo salva (" .. CfgIO.file .. ")"
		else
			statusLabel.Text = "Nenhuma config salva (" .. CfgIO.file .. ")"
		end
		statusLabel.TextColor3 = T.muted
	end
	local function flash(text, color)
		flashToken = flashToken + 1
		local tok = flashToken
		statusLabel.Text = text
		statusLabel.TextColor3 = color
		task.delay(1.6, function()
			if tok ~= flashToken then return end
			idleText()
		end)
	end

	local function mkButton(text, cb)
		local b = new("TextButton", {
			Parent           = PageConfig,
			Size             = UDim2.new(1, 0, 0, ROW_H),
			BackgroundColor3 = T.elem,
			BorderSizePixel  = 0,
			Text             = text,
			Font             = FONT,
			TextSize         = 14,
			TextColor3       = T.text,
			AutoButtonColor  = false,
			LayoutOrder      = nextOrder(PageConfig),
		})
		corner(b, 7)
		strokeOf(b, T.elemStroke, 1)
		b.MouseEnter:Connect(function() tween(b, { BackgroundColor3 = T.elemHover }, EASE6) end)
		b.MouseLeave:Connect(function() tween(b, { BackgroundColor3 = T.elem }, EASE6) end)
		b.MouseButton1Click:Connect(cb)
		return b
	end

	if CfgIO.loaded then
		statusLabel.Text = "Config deste jogo carregada (" .. CfgIO.file .. ")"
		statusLabel.TextColor3 = C_OK
	else
		idleText()
	end

	mkButton("Salvar config", function()
		if CfgIO.save() then
			flash("Config salva!", C_OK)
		else
			flash("Falhou ao salvar", C_BAD)
		end
	end)

	mkButton("Apagar config", function()
		if CfgIO.delete() then
			flash("Config apagada!", C_AMBER)
		else
			flash("Falhou ao apagar", C_BAD)
		end
	end)
end)()

-- abas dividem a largura toda por igual (sem espaco sobrando na direita)
;(function()
	local n = #tabs
	if n > 0 then
		-- o UIListLayout/UIPadding ja desconta o padding lateral do espaco util;
		-- o 24 extra aqui deixava um buraco no fim da linha de abas.
		local off = -((n - 1) * 6) / n
		for _, t in ipairs(tabs) do
			t.btn.Size = UDim2.new(1 / n, off, 0, 28)
			if n >= 5 then t.btn.TextSize = 12 end
		end
	end
end)()

selectTab(tabs[1])
