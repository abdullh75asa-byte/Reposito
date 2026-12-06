local isUiOpen = false
local activeInvite = false

-- حالة اللاعب داخل الفعالية (تجي من السيرفر عبر eventSystem:client:sync)
local inEvent = false
local role = 'player'        -- 'player' | 'host'
local mode = 'battle'
local locked = false         -- القتال مقفول لين تبدأ الفعالية
local canFire = true         -- الأدمن يحدد مين يقدر يطلق
local muted = false
local frozen = false
local spawn = nil
local spawns = nil          -- نقاط ريسبون الديثماتش المتعددة (من السيرفر)
local zone = nil
local zoneBlip = nil
local drawR = nil          -- نصف قطر الرسم (يتحرك بنعومة ورا الزون الحقيقي)
local dying = false
local spawnProtect = false

-- (نسخة خفيفة) ما فيه ثريدات دايمة: كل شي يشتغل فقط وقت ما اللاعب داخل فعالية
local EnsureThreads, StartMaster, EndSpawnProtection
local frameRunning, masterRunning = false, false
local nearWall = false
local lastInEvent = nil

local function SetInEvent(v)
    inEvent = v
    if v then StartMaster() end
    if lastInEvent ~= v then
        lastInEvent = v
        LocalPlayer.state:set('inAdminEvent', v, true)
        TriggerEvent('admin_events:client:stateChanged', v)
    end
end

local eventEndCoords = vector4(157.75, -984.03, 30.09, 165.32)
local ZoneDamagePerSecond = 6

-- الريسبون بالديثماتش: يتوزع على حلقة داخل الزون، ونصف قطرها = نسبة من نصف قطر الزون الحالي.
-- كل ما يصغر الزون يصغر نصف قطر الريسبون ويصير أقرب لنقطة المنتصف.
local RespawnRing   = 0.65   -- بُعد الريسبون من المركز = 65% من نصف قطر الزون
local RespawnJitter = 0.15   -- عشوائية ±15% عشان ما يتكدسون بنفس المكان
local RespawnMinR   = 12.0   -- لو الزون أصغر من كذا (أو ما فيه زون) يرجع لنقطة البداية
local RespawnCandidates = 8   -- كم نقطة نولّد حول الحلقة لما ما فيه نقاط من الأدمن
local RespawnMaxCrowd = 2     -- لو بالنقطة أكثر من كذا لاعب يريسبن بنقطة ثانية
local RespawnCrowdRadius = 15.0 -- نصف قطر الزحمة حول نقطة الريسبون (متر)
local RespawnArmour  = 0      -- درع بعد الريسبون (0 = بدون، 100 = درع كامل)

-- حماية الريسبون (الديثماتش): أول ما يرسبن يصير شفاف وما أحد يقدر يأذيه
local SpawnProtectMs        = 3000  -- مدة الحماية (3 ثواني) تبدأ من لحظة ما تنفتح الشاشة
local SpawnProtectAlpha     = 120   -- الشفافية وقت الحماية (0 = مخفي تماماً، 255 = عادي)
local SpawnProtectBlockFire = true  -- المحمي ما يقدر يطلق وقت الحماية (عشان ما يستغلها)
local protectUntil = 0

-- ============================================================================
--  الصوت (ميوت)
--  الطريقة الافتراضية: native + pma-voice إذا موجود. إذا سيرفرك يستخدم نظام صوت ثاني
--  (saltychat / mumble-voip / ...) عدّل الدالة SetVoiceMuted تحت.
-- ============================================================================
local function SetVoiceMuted(state)
    NetworkSetVoiceActive(not state)
    if GetResourceState('pma-voice') == 'started' then
        pcall(function()
            if state then
                exports['pma-voice']:overrideProximityRange(0.1, true)
            else
                exports['pma-voice']:clearProximityOverride()
            end
        end)
    end
end

local function SetMuted(state)
    if muted == state then return end
    muted = state
    SetVoiceMuted(state)
end

-- ============================================================================
--  الفريز
-- ============================================================================
local function ApplyFreeze(state)
    local ped = PlayerPedId()
    FreezeEntityPosition(ped, state)
    local veh = GetVehiclePedIsIn(ped, false)
    if veh ~= 0 then FreezeEntityPosition(veh, state) end
end

local function SetFrozen(state)
    frozen = state
    if not state then
        ApplyFreeze(false)
        local ped = PlayerPedId()
        SetPedCanRagdoll(ped, true)
        SetPedCanBeDraggedOut(ped, true)
    end
end

-- ============================================================================
--  الزون
-- ============================================================================
local function ClearZoneBlip()
    if zoneBlip then RemoveBlip(zoneBlip) zoneBlip = nil end
end

local function SetZone(z)
    zone = z
    ClearZoneBlip()
    if z then
        drawR = drawR or (z.r + 0.0)
        zoneBlip = AddBlipForRadius(z.x + 0.0, z.y + 0.0, z.z + 0.0, z.r + 0.0)
        SetBlipColour(zoneBlip, 3) -- أزرق
        SetBlipAlpha(zoneBlip, 90)
    else
        drawR = nil
        SendNUIMessage({ action = "storm", on = false })
        SendNUIMessage({ action = "dmZone", meters = nil })
    end
end

-- ============================================================================
--  أدوات
-- ============================================================================
local function RefreshPlayer()
    local ped = PlayerPedId()
    SetEntityHealth(ped, GetEntityMaxHealth(ped))
    ClearPedBloodDamage(ped)
    ResetPedVisibleDamage(ped)
    ClearPedLastWeaponDamage(ped)
    ClearPedLastDamageBone(ped)
    SetPedWetnessHeight(ped, 0.0)
    RestorePlayerStamina(PlayerId(), 1.0)
    SetPlayerInvincible(PlayerId(), false)
end

local function PushStatus()
    SendNUIMessage({
        action = "eventStatus",
        inEvent = inEvent,
        muted = muted,
        frozen = frozen,
        locked = inEvent and (locked or not canFire),
        host = inEvent and role == 'host'
    })
    EnsureThreads()
end

-- يطلّع اللاعب من حالة الفعالية محلياً (يفك الميوت/الفريز/الزون)
local function LeaveEventLocal()
    SetInEvent(false)
    nearWall = false
    locked = false
    canFire = true
    EndSpawnProtection()
    SetMuted(false)
    SetFrozen(false)
    SetZone(nil)
    SetPlayerInvincible(PlayerId(), false)
    SendNUIMessage({ action = "hideFight" })
    SendNUIMessage({ action = "hudOff" })
    PushStatus()
end

local function GetKillerServerId(ped)
    local killerEnt = GetPedSourceOfDeath(ped)
    if killerEnt and killerEnt ~= 0 and IsPedAPlayer(killerEnt) then
        local idx = NetworkGetPlayerIndexFromPed(killerEnt)
        if idx and idx ~= -1 then return GetPlayerServerId(idx) end
    end
    return nil
end

local function TeleportLocal(x, y, z)
    local ped = PlayerPedId()
    FreezeEntityPosition(ped, false) -- لازم نفك الفريز قبل النقل، الفريز يرجع من اللوب
    SetEntityCoords(ped, x + 0.0, y + 0.0, z + 0.0, false, false, false, false)
end

-- ============================================================================
--  فتح/إغلاق قائمة الفعاليات
-- ============================================================================
RegisterNetEvent('eventSystem:client:openLobby')
AddEventHandler('eventSystem:client:openLobby', function(data)
    SetNuiFocus(true, true)
    isUiOpen = true
    SendNUIMessage({ action = "openLobby", data = data })
end)

RegisterNetEvent('eventSystem:client:lobbyUpdate')
AddEventHandler('eventSystem:client:lobbyUpdate', function(data)
    if isUiOpen then
        SendNUIMessage({ action = "lobbyUpdate", data = data })
    end
end)

RegisterNetEvent('eventSystem:client:lookupResult')
AddEventHandler('eventSystem:client:lookupResult', function(res)
    SendNUIMessage({ action = "lookupResult", result = res })
end)

RegisterNetEvent('eventSystem:client:nearbyResult')
AddEventHandler('eventSystem:client:nearbyResult', function(list)
    SendNUIMessage({ action = "nearbyResult", list = list })
end)

-- لوحة تحكم اللاعبين (/events manager): تتحكم بمن يملك صلاحية الفعاليات
RegisterNetEvent('eventSystem:client:openPlayersPanel')
AddEventHandler('eventSystem:client:openPlayersPanel', function(players)
    SetNuiFocus(true, true)
    isUiOpen = true
    SendNUIMessage({ action = "openPlayersPanel", players = players })
end)

RegisterNetEvent('eventSystem:client:updatePlayersPanel')
AddEventHandler('eventSystem:client:updatePlayersPanel', function(players)
    if isUiOpen then
        SendNUIMessage({ action = "updatePlayersPanel", players = players })
    end
end)

RegisterNUICallback('togglePlayerAccess', function(data, cb)
    TriggerServerEvent('eventSystem:server:togglePlayerAccess', data.id, data.grant)
    cb('ok')
end)

RegisterNUICallback('refreshPlayers', function(data, cb)
    TriggerServerEvent('eventSystem:server:requestPlayersList')
    cb('ok')
end)

RegisterNUICallback('closeMenu', function(data, cb)
    SetNuiFocus(false, false)
    isUiOpen = false
    TriggerServerEvent('eventSystem:server:lobbyClosed')
    cb('ok')
end)

-- ============================================================================
--  NUI -> السيرفر
-- ============================================================================
RegisterNUICallback('setupEvent', function(data, cb)
    local ped = PlayerPedId()
    TriggerServerEvent('eventSystem:server:setupEvent', data, GetEntityCoords(ped))
    cb('ok')
end)

RegisterNUICallback('startEvent', function(data, cb)
    TriggerServerEvent('eventSystem:server:startEvent', data and data.type)
    cb('ok')
end)

RegisterNUICallback('addFighter', function(data, cb)
    TriggerServerEvent('eventSystem:server:addFighter', data.id)
    cb('ok')
end)

RegisterNUICallback('setCanFire', function(data, cb)
    TriggerServerEvent('eventSystem:server:setCanFire', data.id, data.state == true)
    cb('ok')
end)

RegisterNUICallback('setAllCanFire', function(data, cb)
    TriggerServerEvent('eventSystem:server:setAllCanFire', data.state == true)
    cb('ok')
end)

RegisterNUICallback('replaceFighter', function(data, cb)
    TriggerServerEvent('eventSystem:server:replaceFighter', data.oldId, data.newId)
    cb('ok')
end)

RegisterNUICallback('endEvent', function(data, cb)
    TriggerServerEvent('eventSystem:server:endEvent')
    cb('ok')
end)

RegisterNUICallback('kickPlayer', function(data, cb)
    TriggerServerEvent('eventSystem:server:kickPlayer', data.id)
    cb('ok')
end)

RegisterNUICallback('setMute', function(data, cb)
    TriggerServerEvent('eventSystem:server:setMuteAll', data.state == true)
    cb('ok')
end)

RegisterNUICallback('setFreeze', function(data, cb)
    TriggerServerEvent('eventSystem:server:setFreezeAll', data.state == true)
    cb('ok')
end)

RegisterNUICallback('bringAll', function(data, cb)
    TriggerServerEvent('eventSystem:server:bringAll', GetEntityCoords(PlayerPedId()))
    cb('ok')
end)

RegisterNUICallback('lookupPlayer', function(data, cb)
    TriggerServerEvent('eventSystem:server:lookupPlayer', data.id)
    cb('ok')
end)

RegisterNUICallback('nearby', function(data, cb)
    TriggerServerEvent('eventSystem:server:nearbyPlayers')
    cb('ok')
end)

RegisterNUICallback('addHost', function(data, cb)
    TriggerServerEvent('eventSystem:server:addHost', data.id)
    cb('ok')
end)

RegisterNUICallback('removeHost', function(data, cb)
    TriggerServerEvent('eventSystem:server:removeHost', data.id)
    cb('ok')
end)

-- ============================================================================
--  دعوة الفعالية (F5 قبول / F6 رفض)
-- ============================================================================
RegisterNetEvent('eventSystem:client:showNotification')
AddEventHandler('eventSystem:client:showNotification', function(eventName, maxPlayers, money, eventType)
    local alreadyWaiting = activeInvite
    activeInvite = true
    SendNUIMessage({
        action = "showNotification",
        name = eventName,
        max = maxPlayers,
        money = money,
        eventType = eventType
    })
    if alreadyWaiting then return end

    CreateThread(function()
        while activeInvite do
            Wait(0)
            if IsControlJustPressed(0, 166) then -- F5 Key
                TriggerServerEvent('eventSystem:server:joinEvent')
                SendNUIMessage({ action = "hideNotification" })
                activeInvite = false
            elseif IsControlJustPressed(0, 167) then -- F6 Key
                SendNUIMessage({ action = "hideNotification" })
                activeInvite = false
            end
        end
    end)
end)

-- الفعالية انتهت: نخفي الدعوة اللي ما انقبلت
RegisterNetEvent('eventSystem:client:eventEnded')
AddEventHandler('eventSystem:client:eventEnded', function()
    activeInvite = false
    SendNUIMessage({ action = "hideNotification" })
end)

RegisterNetEvent('eventSystem:client:showCustomNotification')
AddEventHandler('eventSystem:client:showCustomNotification', function(type, text)
    SendNUIMessage({ action = "showCustomAlert", type = type, text = text })
end)

-- ============================================================================
--  السيرفر -> اللاعب (حالة الفعالية)
-- ============================================================================
RegisterNetEvent('eventSystem:client:sync')
AddEventHandler('eventSystem:client:sync', function(data)
    SetInEvent(true)
    role = data.role
    mode = data.mode
    locked = data.locked
    canFire = data.canFire ~= false
    spawn = data.spawn
    spawns = data.spawns
    SetMuted(data.muted == true)
    SetFrozen(data.frozen == true)
    SetZone(data.zone)
    PushStatus()
end)

RegisterNetEvent('eventSystem:client:zone')
AddEventHandler('eventSystem:client:zone', function(z)
    if inEvent then SetZone(z) end
end)

-- HUD الديثماتش (الوقت / اللاعبين / القتلات / المتصدرين)
RegisterNetEvent('eventSystem:client:dmHud')
AddEventHandler('eventSystem:client:dmHud', function(d)
    if not inEvent then return end
    SendNUIMessage({ action = "dmHud", data = d })
end)

-- نهاية الوقت: شاشة النتيجة
RegisterNetEvent('eventSystem:client:dmEnd')
AddEventHandler('eventSystem:client:dmEnd', function(d)
    if not inEvent then return end
    SendNUIMessage({ action = "dmEnd", data = d })
end)

-- شاشة النتائج النهائية (لكل اللي لعبوا، حتى المقصيين)
RegisterNetEvent('eventSystem:client:eventResults')
AddEventHandler('eventSystem:client:eventResults', function(d)
    d.me = GetPlayerServerId(PlayerId())
    SendNUIMessage({ action = "results", data = d })
end)

-- كيل فيد
RegisterNetEvent('eventSystem:client:killFeed')
AddEventHandler('eventSystem:client:killFeed', function(d)
    if not inEvent then return end
    local me = GetPlayerServerId(PlayerId())
    d.killerMe = (d.killerId == me)
    d.victimMe = (d.victimId == me)
    SendNUIMessage({ action = "killFeed", data = d })
end)

RegisterNetEvent('eventSystem:client:teleportToEvent')
AddEventHandler('eventSystem:client:teleportToEvent', function(coords)
    SetInEvent(true)
    DoScreenFadeOut(500)
    Wait(500)
    -- نفس نقطة بداية الفعالية بالضبط لكل اللاعبين (بدون أي توزيع عشوائي)
    TeleportLocal(coords.x, coords.y, coords.z + 1.0)
    DoScreenFadeIn(500)
end)

-- براينج أول: المنظم يسحبك لمكانه
RegisterNetEvent('eventSystem:client:bringTo')
AddEventHandler('eventSystem:client:bringTo', function(coords)
    if not inEvent then return end
    DoScreenFadeOut(300)
    Wait(300)
    TeleportLocal(coords.x, coords.y, coords.z + 0.5)
    DoScreenFadeIn(300)
end)

RegisterNetEvent('eventSystem:client:fightCountdown')
AddEventHandler('eventSystem:client:fightCountdown', function(seconds)
    if not inEvent then return end
    SendNUIMessage({ action = "fightCountdown", seconds = seconds })
end)

RegisterNetEvent('eventSystem:client:b2bCall')
AddEventHandler('eventSystem:client:b2bCall', function(label, isLast, index)
    if not inEvent then return end
    -- أول نداء: نقفل القتال محلياً. آخر نداء (G2 بـ MT / G3 بـ OL): نفتحه فوراً
    if index == 1 then
        locked = true
        PushStatus()
    elseif isLast and role == 'player' then
        locked = false
        SetPlayerInvincible(PlayerId(), spawnProtect or not canFire)
        PushStatus()
    end
    SendNUIMessage({ action = "b2bCall", label = label, last = isLast == true })
end)

-- باك تو باك: بداية جولة جديدة للفائز (يرجع لنقطة البداية بصحة كاملة)
RegisterNetEvent('eventSystem:client:roundReset')
AddEventHandler('eventSystem:client:roundReset', function(coords)
    if not inEvent then return end
    DoScreenFadeOut(300)
    Wait(300)
    TeleportLocal(coords.x, coords.y, coords.z + 1.0)
    RefreshPlayer()
    DoScreenFadeIn(300)
end)

RegisterNetEvent('eventSystem:client:fightStart')
AddEventHandler('eventSystem:client:fightStart', function()
    if not inEvent then return end
    SendNUIMessage({ action = "fightStart" })
end)

RegisterNetEvent('eventSystem:client:removeFromEvent')
AddEventHandler('eventSystem:client:removeFromEvent', function()
    if not inEvent then return end
    LeaveEventLocal()
    if dying then return end -- ثريد الموت يتكفل بإرجاعه
    local ped = PlayerPedId()
    DoScreenFadeOut(500)
    Wait(500)
    SetEntityCoords(ped, eventEndCoords.x, eventEndCoords.y, eventEndCoords.z, false, false, false, false)
    SetEntityHeading(ped, eventEndCoords.w)
    RefreshPlayer()
    DoScreenFadeIn(500)
end)

-- ============================================================================
--  ثريدات خفيفة (تشتغل عند الحاجة فقط)
-- ============================================================================
local FireBlockedControls = { 24, 257, 140, 141, 142, 263, 264 }
local FrozenBlockedControls = { 21, 22, 23, 75, 44, 36, 38, 46, 51, 47, 74, 73 }
local ZoneDrawDist = 200.0   -- الجدار ينرسم فقط لو أنت أقرب من كذا للجدار (غير كذا صفر)

-- شكل الزون: جدار أزرق سماوي شفاف + خطوط أفقية بيضاء (زي الصورة)
local ZoneWallColor   = { 28, 132, 230 }   -- لون الجدار
local ZoneWallAlpha   = 85                 -- شفافية الجدار
local ZoneStripeColor = { 225, 238, 255 }  -- لون الخطوط البيضاء
local ZoneStripeAlpha = 120                -- شفافية الخطوط
local ZoneStripeH     = 0.45               -- سماكة الخط (متر)
local ZoneStripeGap   = 6.0                -- المسافة بين كل خط والثاني (متر)
local ZoneStripeBelow = 18.0               -- كم متر خطوط تحت مستوى اللاعب
local ZoneStripeAbove = 36.0               -- كم متر خطوط فوق مستوى اللاعب
local ZoneStripeDist  = 70.0               -- الخطوط تنرسم بس لو أنت أقرب من كذا للجدار (أبعد = الجدار بس)
local nearStripes = false

local function NeedBlockFire()
    return role == 'host' or locked or not canFire or (spawnProtect and SpawnProtectBlockFire)
end

local function NeedFrame()
    return inEvent and (NeedBlockFire() or frozen or (zone ~= nil and drawR ~= nil and nearWall))
end

-- ============================================================================
--  حماية الريسبون (شفاف + محد يقدر يطلق عليه)
--  الشفافية تنرسل للاعبين الباقين عبر state bag (حدث واحد، بدون أي لوب عندهم)
-- ============================================================================
local function SetGhost(ped, on)
    if on then SetEntityAlpha(ped, SpawnProtectAlpha, false) else ResetEntityAlpha(ped) end
end

-- يقفل كل أنواع الضرر على الـ ped (رصاص، نار، انفجار، ضرب، سقوط...)
local function SetUndamageable(ped, on)
    SetEntityCanBeDamaged(ped, not on)
    SetEntityProofs(ped, on, on, on, on, on, on, on, on)
    SetEntityInvincible(ped, on)
end

EndSpawnProtection = function()
    if not spawnProtect then return end
    spawnProtect = false
    protectUntil = 0
    local ped = PlayerPedId()
    SetGhost(ped, false)
    SetUndamageable(ped, false)
    SetPlayerInvincible(PlayerId(), inEvent and (role == 'host' or locked or not canFire))
    LocalPlayer.state:set('aeSpawnProt', false, true)
end

-- تبدأ/تمدد الحماية (لو انطلبت مرة ثانية يعيد العداد من جديد)
local function StartSpawnProtection(ms)
    protectUntil = GetGameTimer() + (ms or SpawnProtectMs)
    local ped = PlayerPedId()
    SetPlayerInvincible(PlayerId(), true)
    SetUndamageable(ped, true)
    SetGhost(ped, true)
    if not spawnProtect then
        spawnProtect = true
        LocalPlayer.state:set('aeSpawnProt', true, true)
    end
    EnsureThreads()
end

-- ============================================================================
--  عند باقي اللاعبين: المحمي شفاف + ما ينضرب من جهتهم + ما يقدرون يطلقون عليه أصلاً
--  (لو تصوّب عليه الطلق يتقفل، والضرب باليد يتقفل لو أنت قريب منه)
--  الثريد يشتغل بس وقت فيه لاعب محمي (3 ثواني) ويموت لحاله = صفر استهلاك باقي الوقت
-- ============================================================================
local protectedPlayers = {}   -- [player index] = وقت انتهاء الحماية (احتياط لو ما وصل إلغاء)
local guardRunning = false
local MeleeBlockedControls = { 140, 141, 142, 263, 264 }

local function ApplyRemoteProtect(ply, on)
    local ped = GetPlayerPed(ply)
    if not ped or ped == 0 or not DoesEntityExist(ped) then return end
    SetGhost(ped, on)
    SetPedCanBeTargetted(ped, not on)
    SetEntityCanBeDamaged(ped, not on)
    SetEntityProofs(ped, on, on, on, on, on, on, on, on)
end

local function StartGuard()
    if guardRunning then return end
    guardRunning = true
    CreateThread(function()
        local pid = PlayerId()
        while next(protectedPlayers) do
            local now = GetGameTimer()
            local myPed = PlayerPedId()
            local myPos = GetEntityCoords(myPed)
            local aiming, aimEnt = GetEntityPlayerIsFreeAimingAt(pid)
            for ply, untilT in pairs(protectedPlayers) do
                if now > untilT or not NetworkIsPlayerActive(ply) then
                    protectedPlayers[ply] = nil
                    ApplyRemoteProtect(ply, false)
                else
                    local ped = GetPlayerPed(ply)
                    if aiming and aimEnt == ped then
                        DisablePlayerFiring(pid, true)
                        DisableControlAction(0, 24, true)
                        DisableControlAction(0, 257, true)
                    end
                    if ped ~= 0 and #(myPos - GetEntityCoords(ped)) < 4.0 then
                        for i = 1, #MeleeBlockedControls do DisableControlAction(0, MeleeBlockedControls[i], true) end
                    end
                end
            end
            Wait(0)
        end
        guardRunning = false
    end)
end

AddStateBagChangeHandler('aeSpawnProt', nil, function(bagName, _, value)
    local ply = GetPlayerFromStateBagName(bagName)
    if not ply or ply == 0 or ply == PlayerId() then return end
    if value == true then
        protectedPlayers[ply] = GetGameTimer() + SpawnProtectMs + 3000
        ApplyRemoteProtect(ply, true)
        StartGuard()
    else
        protectedPlayers[ply] = nil
        ApplyRemoteProtect(ply, false)
    end
end)

-- ثريد واحد بس لكل فريم (منع القتال + الفريز + رسم الزون)، ويشتغل فقط لو فيه سبب
EnsureThreads = function()
    if frameRunning or not NeedFrame() then return end
    frameRunning = true
    CreateThread(function()
        local pid = PlayerId()
        local lastT = GetGameTimer()
        while NeedFrame() do
            local now = GetGameTimer()

            if spawnProtect and now >= protectUntil then EndSpawnProtection() end

            if NeedBlockFire() then
                DisablePlayerFiring(pid, true)
                for i = 1, #FireBlockedControls do DisableControlAction(0, FireBlockedControls[i], true) end
            end
            if frozen then
                for i = 1, #FrozenBlockedControls do DisableControlAction(0, FrozenBlockedControls[i], true) end
            end

            local zn, r = zone, drawR
            if zn and r and nearWall then
                local dt = math.min(now - lastT, 500)
                local target = zn.r + 0.0
                if r ~= target then
                    r = r + (target - r) * (1.0 - 0.97 ^ (dt / 16.67))
                    if math.abs(target - r) < 0.05 then r = target end
                    drawR = r
                end
                local d = r * 2.0
                local zx, zy = zn.x + 0.0, zn.y + 0.0
                DrawMarker(1, zx, zy, zn.z - 250.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, d, d, 600.0,
                    ZoneWallColor[1], ZoneWallColor[2], ZoneWallColor[3], ZoneWallAlpha, false, false, 2, false, nil, nil, false)

                -- الخطوط الأفقية: ثابتة بالعالم (ما تتحرك مع اللاعب) وبس حوالين مستواه
                if nearStripes then
                    local pz = GetEntityCoords(PlayerPedId()).z
                    local ds = d + 0.12 -- أعرض شوي من الجدار عشان ما تتداخل معه
                    local z = math.floor((pz - ZoneStripeBelow) / ZoneStripeGap) * ZoneStripeGap
                    local top = pz + ZoneStripeAbove
                    while z <= top do
                        DrawMarker(1, zx, zy, z, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, ds, ds, ZoneStripeH,
                            ZoneStripeColor[1], ZoneStripeColor[2], ZoneStripeColor[3], ZoneStripeAlpha, false, false, 2, false, nil, nil, false)
                        z = z + ZoneStripeGap
                    end
                end
            end
            lastT = now
            Wait(0)
        end
        frameRunning = false
    end)
end

-- مواقع باقي لاعبين الفعالية (اللي حولي) عشان نبعد الريسبون عنهم
local function OtherEventPlayersCoords()
    local list = {}
    local me = PlayerId()
    for _, pl in ipairs(GetActivePlayers()) do
        if pl ~= me then
            local ped = GetPlayerPed(pl)
            if ped and ped ~= 0 and DoesEntityExist(ped) and not IsEntityDead(ped) then
                local st = Player(GetPlayerServerId(pl)).state
                if st and st.inAdminEvent then list[#list + 1] = GetEntityCoords(ped) end
            end
        end
    end
    return list
end

-- نقطة الريسبون بالديثماتش:
--   1) نقاط الأدمن (/dmspawn) اللي داخل الزون الحالي، وإلا
--   2) نقاط مولّدة حول الحلقة داخل الزون (تقرب للمنتصف كل ما يصغر)
--   وبعدها نختار من الأبعد عن باقي اللاعبين (عشوائي بين أفضل 3) عشان ما يتكرر نفس المكان.
local function PickRespawn()
    local zn = zone
    local base = vector3(spawn.x + 0.0, spawn.y + 0.0, spawn.z + 0.0)
    local zoneOk = zn and (zn.r or 0) >= RespawnMinR
    local cands = {}

    if spawns and #spawns > 0 then
        for _, p in ipairs(spawns) do
            local inside = true
            if zoneOk then
                inside = #(vector2(p.x + 0.0, p.y + 0.0) - vector2(zn.x + 0.0, zn.y + 0.0)) <= (zn.r + 0.0) * 0.92
            end
            if inside then
                cands[#cands + 1] = { x = p.x + 0.0, y = p.y + 0.0, z = p.z + 0.0, h = p.h, fixed = true }
            end
        end
    end

    if #cands == 0 then
        if not zoneOk then return base, nil end
        local step = (2.0 * math.pi) / RespawnCandidates
        local offset = math.random() * step
        for i = 0, RespawnCandidates - 1 do
            local ang = offset + i * step + (math.random() - 0.5) * step * 0.5
            local dist = (zn.r + 0.0) * (RespawnRing + (math.random() * 2.0 - 1.0) * RespawnJitter)
            cands[#cands + 1] = { x = zn.x + math.cos(ang) * dist, y = zn.y + math.sin(ang) * dist, z = nil, fixed = false }
        end
    end

    -- نرتب النقاط: الأبعد عن باقي اللاعبين أول
    local others = OtherEventPlayersCoords()
    local free = 0
    for _, cd in ipairs(cands) do
        local best, crowd = 100000.0, 0
        for _, oc in ipairs(others) do
            local d = #(vector2(cd.x, cd.y) - vector2(oc.x, oc.y))
            if d < best then best = d end
            if d <= RespawnCrowdRadius then crowd = crowd + 1 end
        end
        cd.crowd = crowd
        cd.crowded = crowd > RespawnMaxCrowd
        if not cd.crowded then free = free + 1 end
        cd.score = best + math.random() * 5.0 -- شوية عشوائية
    end
    -- النقاط الزحمة (أكثر من لاعبين) تروح للآخر، وبينها الأقل زحمة أول
    table.sort(cands, function(a, b)
        if a.crowded ~= b.crowded then return not a.crowded end
        if a.crowded then return a.crowd < b.crowd end
        return a.score > b.score
    end)

    -- نختار عشوائي من أفضل 3 (من النقاط الفاضية فقط؛ لو كلها زحمة ناخذ الأقل زحمة)
    local topN = (free > 0) and math.min(3, free) or 1
    local pick = math.random(1, topN)
    cands[1], cands[pick] = cands[pick], cands[1]

    -- نجرب النقاط بالترتيب لين نلقى أرض (الشاشة مظلمة وقت الريسبون)
    for i = 1, math.min(#cands, 4) do
        local cd = cands[i]
        if cd.fixed then
            return vector3(cd.x, cd.y, cd.z), cd.h
        end
        local z = nil
        for _ = 1, 12 do
            RequestCollisionAtCoord(cd.x, cd.y, zn.z + 0.0)
            local found, gz = GetGroundZFor_3dCoord(cd.x, cd.y, zn.z + 120.0, false)
            if found then z = gz break end
            Wait(60)
        end
        if z then return vector3(cd.x, cd.y, z), nil end
    end
    return base, nil -- ما لقينا أرض: نرجع لنقطة البداية
end

-- نسخة آمنة: أي خطأ داخل الاختيار ما يوقف الريسبون (يرجع لنقطة البداية)
local function SafePickRespawn()
    local ok, rp, rh = pcall(PickRespawn)
    if ok and rp then return rp, rh end
    if not ok then print('[admin-events] PickRespawn error: ' .. tostring(rp)) end
    if spawn then return vector3(spawn.x + 0.0, spawn.y + 0.0, spawn.z + 0.0), nil end
    local c2 = GetEntityCoords(PlayerPedId())
    return c2, nil
end

-- يتأكد إن اللاعب صار حي فعلاً: يعيد الإحياء لين يصير الـ ped حي (حتى 8 محاولات)
local function EnsureAlive(x, y, z, h)
    for _ = 1, 8 do
        local ped = PlayerPedId()
        if not IsEntityDead(ped) then return true end
        NetworkResurrectLocalPlayer(x, y, z, h, true, false)
        Wait(200)
        ped = PlayerPedId()
        ClearPedTasksImmediately(ped)
        SetEntityHealth(ped, GetEntityMaxHealth(ped))
    end
    return not IsEntityDead(PlayerPedId())
end

-- سكربت الإسعاف يمسك حالة الموت عنده (isDead) حتى لو الـ ped انعش، فنطلب منه ينعشنا.
-- يشتغل تلقائياً مع qb-hospital / qb-ambulancejob إذا كانوا شغالين، وما يحتاج أي تعديل فيهم.
local AmbulanceResources = { 'qb-hospital', 'qb-ambulancejob' }
local function ReviveAmbulanceScript()
    for _, res in ipairs(AmbulanceResources) do
        if GetResourceState(res) == 'started' then
            TriggerServerEvent('hospital:server:SetDeathStatus', false)
            TriggerServerEvent('hospital:server:SetLaststandStatus', false)
            TriggerEvent('hospital:client:Revive')
            return
        end
    end
end

-- يفك حالة الموت من جهة السكربت نفسه
local function ClearDeathState()
    local ped = PlayerPedId()
    LocalPlayer.state:set('isDead', false, true)
    LocalPlayer.state:set('dead', false, true)
    ClearPedTasksImmediately(ped)
    FreezeEntityPosition(ped, false)
    SetPlayerControl(PlayerId(), true, 0)
    SetPedCanRagdoll(ped, true)
    StopScreenEffect('DeathFailOut')
    AnimpostfxStopAll()
    ClearTimecycleModifier()
    ResetPedMovementClipset(ped, 0.0)
    if not spawnProtect then SetEntityInvincible(ped, false) end
end

-- يرجع اللاعب حي ومنعش بعد الإحياء (صحة كاملة + درع اختياري) ويثبّتها لثواني
local function HealAfterRespawn(x, y, z, h)
    EnsureAlive(x, y, z, h)
    ReviveAmbulanceScript()
    Wait(150)
    EnsureAlive(x, y, z, h)
    ClearDeathState()
    RefreshPlayer()
    local ped = PlayerPedId()
    SetEntityHealth(ped, GetEntityMaxHealth(ped))
    if RespawnArmour > 0 then SetPedArmour(ped, RespawnArmour) end
    ClearPedTasksImmediately(ped)

    -- لو سكربت ثاني نزّل الصحة أو رجّعه ميت بعد الإحياء، نثبّته كم ثانية
    CreateThread(function()
        local startT = GetGameTimer()
        local untilT = startT + 3000
        local revivedAgain = false
        while GetGameTimer() < untilT and inEvent do
            -- طلب الإنعاش من سكربت الإسعاف مرتين بس: واحد فوق + واحد بعد ~0.8 ثانية
            if not revivedAgain and GetGameTimer() - startT > 800 then
                revivedAgain = true
                ReviveAmbulanceScript()
                ClearDeathState()
            end
            local p = PlayerPedId()
            if IsEntityDead(p) then
                NetworkResurrectLocalPlayer(x, y, z, h, true, false)
                Wait(150)
                p = PlayerPedId()
                ClearPedTasksImmediately(p)
            end
            local maxH = GetEntityMaxHealth(p)
            if GetEntityHealth(p) < maxH then SetEntityHealth(p, maxH) end
            Wait(500)
        end
    end)
end

-- ريستارت الديثماتش من الأدمن: الكل يرجع لنقطة ريسبون بصحة كاملة
RegisterNetEvent('eventSystem:client:dmRestart')
AddEventHandler('eventSystem:client:dmRestart', function()
    if not inEvent or dying or role ~= 'player' or not spawn then return end
    dying = true
    DoScreenFadeOut(300)
    Wait(300)
    local rp, rh = SafePickRespawn()
    local heading = rh or (math.random() * 360.0)
    local ped = PlayerPedId()
    if IsEntityDead(ped) then
        NetworkResurrectLocalPlayer(rp.x, rp.y, rp.z + 1.0, heading, true, false)
    else
        SetEntityCoords(ped, rp.x, rp.y, rp.z + 1.0, false, false, false, false)
        SetEntityHeading(ped, heading)
    end
    Wait(100)
    StartSpawnProtection()
    HealAfterRespawn(rp.x, rp.y, rp.z + 1.0, heading)
    StartSpawnProtection() -- الـ 3 ثواني تبدأ من لحظة ما تنفتح الشاشة
    DoScreenFadeIn(500)
    dying = false
end)

-- الموت: باتل رويال يطلعك، الديثماتش يرجعك حي فوراً لنقطة ريسبون
local function HandleDeath(ped)
    local killer = GetKillerServerId(ped)
    local isDeathmatch = (mode == 'deathmatch')
    if not isDeathmatch then LeaveEventLocal() end
    TriggerServerEvent('eventSystem:server:playerDied', killer)
    DoScreenFadeOut(200)
    Wait(250)

    local stayInEvent = isDeathmatch and inEvent and spawn ~= nil
    if stayInEvent then
        local rp, rh = SafePickRespawn()
        local rx, ry, rz, rhd = rp.x, rp.y, rp.z + 1.0, rh or (math.random() * 360.0)
        NetworkResurrectLocalPlayer(rx, ry, rz, rhd, true, false)
        StartSpawnProtection() -- محمي من أول لحظة (حتى قبل ما تنفتح الشاشة)
        Wait(50)
        HealAfterRespawn(rx, ry, rz, rhd) -- يتأكد إنه حي وبصحة كاملة
        StartSpawnProtection() -- الـ 3 ثواني تبدأ من لحظة ما تنفتح الشاشة
    else
        NetworkResurrectLocalPlayer(eventEndCoords.x, eventEndCoords.y, eventEndCoords.z, eventEndCoords.w, true, false)
        Wait(100)
        RefreshPlayer()
    end
end

-- ============================================================================
--  ربط مع سكربت السيف زون (أو أي سكربت ثاني):
--    exports['admin-events']:IsInEvent()        -> true إذا اللاعب داخل فعالية
--    LocalPlayer.state.inAdminEvent             -> نفس القيمة (يقدر يقراها أي سكربت)
--  وأحداث تنرسل محلياً: 'admin_events:client:stateChanged' (inEvent)
-- ============================================================================
exports('IsInEvent', function() return inEvent end)

-- الموت: نفحصه من مكان واحد (حدث اللعبة فوري + فحص احتياطي كل 0.5 ثانية)
local function CheckDeath()
    if dying or not inEvent then return end
    local ped = PlayerPedId()
    if not IsEntityDead(ped) then return end
    dying = true
    local ok, err = pcall(HandleDeath, ped)
    if not ok then
        print('[admin-events] respawn error: ' .. tostring(err))
        pcall(function()
            local p = PlayerPedId()
            local pc = GetEntityCoords(p)
            NetworkResurrectLocalPlayer(pc.x, pc.y, pc.z + 0.5, GetEntityHeading(p), true, false)
            Wait(100)
            RefreshPlayer()
        end)
    end
    DoScreenFadeIn(400)
    dying = false
end

-- حدث اللعبة: ينطلق بس لما أحد ينضرب، فما يكلف شي (بدل ما نفحص الموت كل ربع ثانية)
AddEventHandler('gameEventTriggered', function(name, args)
    if not inEvent or dying or name ~= 'CEventNetworkEntityDamage' then return end
    if args[1] ~= PlayerPedId() then return end
    if args[6] ~= 1 and not IsEntityDead(args[1]) then return end -- ضربة عادية مب قاتلة
    CreateThread(function() Wait(0) CheckDeath() end)
end)

-- ثريد واحد بطيء (كل 0.5 ثانية) لكل شي ثاني، ويموت لما يطلع اللاعب من الفعالية.
-- خارج الفعالية: ما فيه ثريد شغال أبداً = استهلاك 0.00
StartMaster = function()
    if masterRunning then return end
    masterRunning = true
    CreateThread(function()
        local n = 0
        local lastOut, lastMeters = nil, nil
        local pid = PlayerId()
        while inEvent do
            Wait(500)
            if not inEvent then break end
            n = n + 1

            CheckDeath() -- احتياطي لو الحدث ما انطلق
            if spawnProtect and GetGameTimer() >= protectUntil then EndSpawnProtection() end

            if not dying then
                local ped = PlayerPedId()
                SetPlayerInvincible(pid, role == 'host' or locked or spawnProtect or not canFire)
                if frozen then
                    ApplyFreeze(true)
                    SetPedCanRagdoll(ped, false)
                    SetPedCanBeDraggedOut(ped, false)
                end
                if IsPedCuffed(ped) then
                    SetEnableHandcuffs(ped, false)
                    ClearPedSecondaryTask(ped)
                end

                local out = false
                local zn = zone
                if zn and drawR then
                    local c = GetEntityCoords(ped)
                    local dist = #(vector2(c.x, c.y) - vector2(zn.x + 0.0, zn.y + 0.0))
                    out = dist > drawR
                    if not frameRunning or not nearWall then drawR = zn.r + 0.0 end -- بعيد عن الجدار: بدون أنيميشن
                    local wallDist = math.abs(drawR - dist)
                    nearWall = wallDist < ZoneDrawDist
                    nearStripes = wallDist < ZoneStripeDist
                    if mode == 'deathmatch' then
                        local meters = math.floor((zn.r + 0.0) - dist)
                        if meters ~= lastMeters then
                            lastMeters = meters
                            SendNUIMessage({ action = "dmZone", meters = meters })
                        end
                    end

                    -- ضرر خارج الزون (كل ثانية)
                    if n % 2 == 0 and dist > zn.r and role == 'player' and not locked and not spawnProtect and not IsEntityDead(ped) then
                        SetEntityHealth(ped, math.max(0, GetEntityHealth(ped) - ZoneDamagePerSecond))
                        SendNUIMessage({ action = "showCustomAlert", type = "error", text = "⚠️ أنت خارج الزون! ارجع للمنطقة" })
                    end
                else
                    nearWall = false
                    nearStripes = false
                    lastMeters = nil
                end
                if out ~= lastOut then
                    lastOut = out
                    SendNUIMessage({ action = "storm", on = out })
                end
                EnsureThreads()
            end

            -- الميوت: نعيد تطبيقه كل ثانيتين بس
            if n % 4 == 0 and muted then SetVoiceMuted(true) end
        end
        masterRunning = false
    end)
end

-- حالة البداية (مرة وحدة)
CreateThread(function()
    Wait(250)
    SetInEvent(inEvent)
end)

-- لو انحذف الريسورس وأنت مكتوم/مجمد
AddEventHandler('onResourceStop', function(resourceName)
    if resourceName ~= GetCurrentResourceName() then return end
    if muted then SetVoiceMuted(false) end
    if frozen then ApplyFreeze(false) end
    ClearZoneBlip()
    SetPlayerInvincible(PlayerId(), false)
    if spawnProtect then
        ResetEntityAlpha(PlayerPedId())
        SetUndamageable(PlayerPedId(), false)
        LocalPlayer.state:set('aeSpawnProt', false, true)
    end
    for ply in pairs(protectedPlayers) do ApplyRemoteProtect(ply, false) end
end)
