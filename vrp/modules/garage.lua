-- https://github.com/ImagicTheCat/vRP
-- MIT license (see LICENSE or vrp/vRPShared.lua)

if not vRP.modules.garage then return end

local lang = vRP.lang

-- NOTE: The native garage system (menus, buying/selling/renting,
-- spawning/storing vehicles, garage areas, blips and map entities) has been
-- removed from this module to avoid conflicts with an external, independent
-- garage resource, which is now responsible for that functionality.
--
-- This module only keeps the vehicle support features that are still used
-- by the framework and by other extensions/resources:
--   - vehicle trunk (chest) support
--   - lock/unlock, engine on/off
--   - vehicle menu (trunk, lock, engine, trailer/towtruck/cargobob detach)
--   - plate customization
--   - repair kit / replace vehicle
--   - ask trunk (open another player's vehicle trunk)
--   - per-vehicle state (customization/condition/position/rotation/locked)
--     persistence, used by other resources (e.g. the external garage) to
--     keep vehicle customization and condition across sessions
local Garage = class("Garage", vRP.Extension)

-- SUBCLASS

Garage.User = class("User")

-- get vehicle model state table (may be async)
-- state: customization, condition, position, rotation, locked
function Garage.User:getVehicleState(model)
  local state = self.vehicle_states[model]
  if not state then -- load state
    local sdata = vRP:getCData(self.cid, "vRP:vehicle_state:"..model)
    if sdata and string.len(sdata) > 0 then
      state = msgpack.unpack(sdata)
    else
      state = {}
    end

    self.vehicle_states[model] = state
  end

  return state
end

-- STATIC

-- get vehicle trunk chest id by character id and model
function Garage.getVehicleChestId(cid, model)
  return "vehtrunk:"..cid.."_"..model
end

-- PRIVATE METHODS

-- menu: vehicle customization
local function menu_vehicle_custom(self)
  local function m_plate(menu)
    local user = menu.user
    local model = self.remote.getNearestOwnedVehicle(user.source, 7)
    local in_vehicle = self.remote.isInVehicle(user.source)
    local custom = {}
    local veh

    if in_vehicle then
      if model then
        custom.plate_txt = user:prompt(lang.custom.plate_txt.prompt(),"")
        vRP.EXT.Base.remote._notify(user.source, lang.custom.plate_txt.completed({custom.plate_txt}))
        self.remote._setVehicleCustomization(user.source, veh, custom)
      else
        vRP.EXT.Base.remote._notify(user.source, "Must be in Owned Vehicle")
      end
    else
      vRP.EXT.Base.remote._notify(user.source, "Must be in Vehicle")
    end
  end

  vRP.EXT.GUI:registerMenuBuilder("vehicle.custom", function(menu)
    menu.title = lang.custom.title()
    menu.css.header_color = "rgba(255,125,0,0.75)"

    menu:addOption(lang.custom.plate_txt.title(), m_plate, lang.custom.plate_txt.description())
  end)
end

-- menu: vehicle
local function menu_vehicle(self)
  -- open trunk
  local function m_trunk(menu)
    local user = menu.user
    local model = menu.data.model

    local chestid = Garage.getVehicleChestId(user.cid, model)
    local max_weight = self.cfg.vehicle_chest_weights[menu.data.model] or self.cfg.default_vehicle_chest_weight

    -- open chest
    self.remote._vc_openDoor(user.source, model, 5)
    local smenu = user:openChest(chestid, max_weight, function()
      self.remote._vc_closeDoor(user.source, model, 5)
    end)

    if smenu then
      menu:listen("remove", function()
        user:closeMenu(smenu)
      end)
    end
  end

  -- detach trailer
  local function m_detach_trailer(menu)
    local user = menu.user
    local model = menu.data.model

    self.remote._vc_detachTrailer(user.source, model)
  end

  -- detach towtruck
  local function m_detach_towtruck(menu)
    local user = menu.user
    local model = menu.data.model

    self.remote._vc_detachTowTruck(user.source, model)
  end

  -- detach cargobob
  local function m_detach_cargobob(menu)
    local user = menu.user
    local model = menu.data.model

    self.remote._vc_detachCargobob(user.source, model)
  end

  -- lock/unlock
  local function m_lock(menu)
    local user = menu.user
    local model = menu.data.model

    local locked = self.remote.vc_toggleLock(user.source, model)
    if locked ~= nil then
      vRP.EXT.Base.remote._notify(user.source, (locked and lang.vehicle.lock.locked() or lang.vehicle.lock.unlocked()))
    end
  end

  -- engine on/off
  local function m_engine(menu)
    local user = menu.user
    local model = menu.data.model

    self.remote._vc_toggleEngine(user.source, model)
  end

  -- customization
  local function m_custom(menu)
    local user = menu.user
    user:openMenu("vehicle.custom")
  end

  vRP.EXT.GUI:registerMenuBuilder("vehicle", function(menu)
    menu.title = lang.vehicle.title()
    menu.css.header_color = "rgba(255,125,0,0.75)"

    menu:addOption(lang.vehicle.trunk.title(), m_trunk, lang.vehicle.trunk.description())
    menu:addOption(lang.vehicle.detach_trailer.title(), m_detach_trailer, lang.vehicle.detach_trailer.description())
    menu:addOption(lang.vehicle.detach_towtruck.title(), m_detach_towtruck, lang.vehicle.detach_towtruck.description())
    menu:addOption(lang.vehicle.detach_cargobob.title(), m_detach_cargobob, lang.vehicle.detach_cargobob.description())
    menu:addOption(lang.vehicle.lock.title(), m_lock, lang.vehicle.lock.description())
    menu:addOption(lang.vehicle.engine.title(), m_engine, lang.vehicle.engine.description())
    menu:addOption(lang.vehicle.custom.title(), m_custom, lang.vehicle.custom.description())
  end)
end

-- METHODS

function Garage:__construct()
  vRP.Extension.__construct(self)

  -- NOTE: cfg/garages is still loaded for the settings used by the
  -- remaining vehicle support features (e.g. trunk chest weights).
  -- Garage list/types/economy settings are no longer used here since the
  -- external garage resource manages ownership, buying, selling, renting
  -- and spawning on its own.
  self.cfg = module("cfg/garages")

  -- items
  vRP.EXT.Inventory:defineItem("repairkit", lang.item.repairkit.name(), lang.item.repairkit.description(), nil, 0.5)

  -- fperms
  vRP.EXT.Group:registerPermissionFunction("in_vehicle", function(user, params)
    return self.remote.isInVehicle(user.source)
  end)

  vRP.EXT.Group:registerPermissionFunction("in_owned_vehicle", function(user, params)
    local model = self.remote.getInOwnedVehicleModel(user.source)
    if model then
      if params[2] then
        return model == params[2]
      end

      return true
    end

    return false
  end)

  -- menu
  menu_vehicle(self)
  menu_vehicle_custom(self)

  -- main menu

  local function m_vehicle(menu)
    local user = menu.user

    -- check vehicle
    local model = self.remote.getNearestOwnedVehicle(user.source, 7)
    if model then
      local menu = user:openMenu("vehicle", {model = model})

      local running = true
      menu:listen("remove", function(menu)
        running = false
      end)

      -- task: close menu if not next to the vehicle
      Citizen.CreateThread(function()
        while running do
          Citizen.Wait(8000)
          local check_model = self.remote.getNearestOwnedVehicle(user.source, 7)
          if model ~= check_model then
            user:closeMenu(menu)
          end
        end
      end)
    else
      vRP.EXT.Base.remote._notify(user.source,lang.vehicle.no_owned_near())
    end
  end

  -- ask trunk (open other user car chest)
  local function m_asktrunk(menu)
    local user = menu.user

    local nuser
    local nplayer = vRP.EXT.Base.remote.getNearestPlayer(user.source,10)
    if nplayer then nuser = vRP.users_by_source[nplayer] end

    if nuser then
      vRP.EXT.Base.remote._notify(user.source,lang.vehicle.asktrunk.asked())
      if nuser:request(lang.vehicle.asktrunk.request(),15) then -- request accepted, open trunk
        local model = self.remote.getNearestOwnedVehicle(nuser.source,7)
        if model then
          local chestid = Garage.getVehicleChestId(nuser.cid, model)
          local max_weight = self.cfg.vehicle_chest_weights[model] or self.cfg.default_vehicle_chest_weight

          -- open chest
          local cb_out = function(chestid, fullid, amount)
            local citem = vRP.EXT.Inventory:computeItem(fullid)
            if citem then
              vRP.EXT.Base.remote._notify(nuser.source,lang.inventory.give.given({citem.name,amount}))
            end
          end

          local cb_in = function(chest_id, fullid, amount)
            local citem = vRP.EXT.Inventory:computeItem(fullid)
            if citem then
              vRP.EXT.Base.remote._notify(nuser.source,lang.inventory.give.received({citem.name,amount}))
            end
          end

          self.remote._vc_openDoor(nuser.source, model, 5)
          local smenu = user:openChest(chestid, max_weight, function()
            self.remote._vc_closeDoor(nuser.source, model, 5)
          end,cb_in,cb_out)

          local running = true
          smenu:listen("remove", function(menu)
            running = false
          end)

          -- task: close menu if not next to the vehicle
          Citizen.CreateThread(function()
            while running do
              Citizen.Wait(8000)
              local check_model = self.remote.getNearestOwnedVehicle(user.source, 7)
              if model ~= check_model then
                user:closeMenu(menu)
              end
            end
          end)
        else
          vRP.EXT.Base.remote._notify(user.source,lang.vehicle.no_owned_near())
          vRP.EXT.Base.remote._notify(nuser.source,lang.vehicle.no_owned_near())
        end
      else
        vRP.EXT.Base.remote._notify(user.source,lang.common.request_refused())
      end
    else
      vRP.EXT.Base.remote._notify(user.source,lang.common.no_player_near())
    end
  end

  -- repair nearest vehicle
  local function m_repair(menu)
    local user = menu.user

    -- anim and repair
    if user:tryTakeItem("repairkit",1) then
      vRP.EXT.Base.remote._playAnim(user.source,false,{task="WORLD_HUMAN_WELDING"},false)
      SetTimeout(15000, function()
        self.remote._fixNearestVehicle(user.source,7)
        vRP.EXT.Base.remote._stopAnim(user.source,false)
      end)
    end
  end

  -- replace nearest vehicle
  local function m_replace(menu)
    local user = menu.user
    self.remote._replaceNearestVehicle(user.source,7)
  end

  vRP.EXT.GUI:registerMenuBuilder("main", function(menu)
    local user = menu.user

    -- add vehicle entry
    menu:addOption(lang.vehicle.title(), m_vehicle)

    -- add ask trunk
    menu:addOption(lang.vehicle.asktrunk.title(), m_asktrunk)

    -- add repair/replace functions
    if user:hasPermission("vehicle.repair") then
      menu:addOption(lang.vehicle.repair.title(), m_repair, lang.vehicle.repair.description())
    end
    if user:hasPermission("vehicle.replace") then
      menu:addOption(lang.vehicle.replace.title(), m_replace, lang.vehicle.replace.description())
    end
  end)
end

-- EVENT
Garage.event = {}

function Garage.event:characterLoad(user)
  user.vehicle_states = {}
end

function Garage.event:characterUnload(user)
  self.remote._setStateReady(user.source, false)

  -- save vehicle states
  for model, state in pairs(user.vehicle_states) do
    vRP:setCData(user.cid, "vRP:vehicle_state:"..model, msgpack.pack(state))
  end
end

function Garage.event:save()
  for id, user in pairs(vRP.users) do
    -- save vehicle states
    for model, state in pairs(user.vehicle_states) do
      vRP:setCData(user.cid, "vRP:vehicle_state:"..model, msgpack.pack(state))
    end
  end
end

function Garage.event:playerStateLoaded(user)
  if user.cdata.state.in_owned_vehicle then
    self.remote._putInOwnedVehicle(user.source, user.cdata.state.in_owned_vehicle)
  end

  self.remote._setStateReady(user.source, true)
end

-- TUNNEL
Garage.tunnel = {}

-- update per-model vehicle state (customization/condition/position/rotation/locked)
-- used by other resources (e.g. the external garage) to persist vehicle state
function Garage.tunnel:updateVehicleStates(states)
  local user = vRP.users_by_source[source]

  if user then
    for model, state in pairs(states) do
      local vstate = user:getVehicleState(model)

      if state.customization then
        vstate.customization = state.customization
      end

      if state.condition then
        vstate.condition = state.condition
      end

      if state.position then vstate.position = state.position end
      if state.rotation then vstate.rotation = state.rotation end

      if state.locked ~= nil then vstate.locked = state.locked end
    end
  end
end

vRP:registerExtension(Garage)