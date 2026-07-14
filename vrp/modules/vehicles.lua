-- ============================================================
--  vrp_vehicles_db.lua
--  Módulo vRP2 — integração com tabela vrp_user_vehicles
--  Coloque em: vrp/modules/vrp_vehicles_db.lua
--  E registre em: vrp/cfg/modules.lua  →  ["vrp_vehicles_db"] = true
-- ============================================================
--
--  O QUE ESTE MÓDULO FAZ:
--  • Ao carregar o personagem: lê os veículos da tabela SQL e
--    injeta em user.cdata.vehicles (mantendo 100% de compatibilidade
--    com o sistema original de garagem do vRP2).
--  • Ao descarregar / salvar: persiste compras, vendas, aluguel e
--    modificações de volta no banco via oxmysql.
--  • Expõe funções auxiliares para uso em scripts externos de
--    garagem moderna ou concessionária:
--      vRP.EXT.Vehicles:getUserVehicles(user_id)   → tabela
--      vRP.EXT.Vehicles:addVehicle(user_id, model, plate, mods)
--      vRP.EXT.Vehicles:removeVehicle(user_id, model)
--      vRP.EXT.Vehicles:setModifications(user_id, model, mods_json)
--      vRP.EXT.Vehicles:setPlate(user_id, model, plate)
-- ============================================================

if not vRP.modules.vehicles then return end

local Vehicles = class("Vehicles", vRP.Extension)

-- ──────────────────────────────────────────────────────────────
--  HELPERS INTERNOS
-- ──────────────────────────────────────────────────────────────

-- Serializa modificações Lua → JSON string para o banco
local function modsToJson(mods)
  if type(mods) == "table" then
    return json.encode(mods)
  elseif type(mods) == "string" then
    return mods
  end
  return "{}"
end

-- Deserializa JSON string → tabela Lua
local function jsonToMods(str)
  if str and str ~= "" then
    local ok, result = pcall(json.decode, str)
    if ok and type(result) == "table" then
      return result
    end
  end
  return {}
end

-- ──────────────────────────────────────────────────────────────
--  QUERIES SQL
-- ──────────────────────────────────────────────────────────────

vRP:prepare("Vehicles/tables", [[
CREATE TABLE IF NOT EXISTS vrp_user_vehicles(
  user_id INTEGER,
  vehicle VARCHAR(255),
  vehicle_plate VARCHAR(255),
  rented BOOLEAN,
  rentedid VARCHAR(255),
  rentedtime VARCHAR(255),
  modifications TEXT,
  CONSTRAINT pk_user_vehicles PRIMARY KEY(user_id, vehicle),
  CONSTRAINT fk_user_vehicles_users FOREIGN KEY(user_id) REFERENCES vrp_users(id) ON DELETE CASCADE
);
]])

vRP:prepare("Vehicles/get_vehicles", [[
SELECT vehicle, vehicle_plate, rented, rentedid, rentedtime, modifications
FROM vrp_user_vehicles WHERE user_id = @user_id
]])

vRP:prepare("Vehicles/upsert_vehicle", [[
INSERT INTO vrp_user_vehicles
  (user_id, vehicle, vehicle_plate, rented, rentedid, rentedtime, modifications)
VALUES
  (@user_id, @vehicle, @vehicle_plate, @rented, @rentedid, @rentedtime, @modifications)
ON DUPLICATE KEY UPDATE
  vehicle_plate = VALUES(vehicle_plate),
  rented = VALUES(rented),
  rentedid = VALUES(rentedid),
  rentedtime = VALUES(rentedtime),
  modifications = VALUES(modifications)
]])

vRP:prepare("Vehicles/remove_vehicle", [[
DELETE FROM vrp_user_vehicles WHERE user_id = @user_id AND vehicle = @vehicle
]])

vRP:prepare("Vehicles/set_modifications", [[
UPDATE vrp_user_vehicles SET modifications = @modifications WHERE user_id = @user_id AND vehicle = @vehicle
]])

vRP:prepare("Vehicles/set_plate", [[
UPDATE vrp_user_vehicles SET vehicle_plate = @vehicle_plate WHERE user_id = @user_id AND vehicle = @vehicle
]])

async(function() vRP:execute("Vehicles/tables") end)

-- Carrega todos os veículos de um user_id
local function db_loadVehicles(user_id, cb)
  cb(vRP:query("Vehicles/get_vehicles", { user_id = user_id }) or {})
end

-- Insere ou atualiza um veículo
local function db_upsertVehicle(user_id, model, plate, rented, rentedid, rentedtime, mods_json)
  vRP:execute("Vehicles/upsert_vehicle", {
    user_id = user_id,
    vehicle = model,
    vehicle_plate = plate or "",
    rented = rented or 0,
    rentedid = rentedid or "",
    rentedtime = rentedtime or "",
    modifications = mods_json or "{}"
  })
end

-- Remove um veículo do banco
local function db_removeVehicle(user_id, model)
  vRP:execute("Vehicles/remove_vehicle", { user_id = user_id, vehicle = model })
end

-- ──────────────────────────────────────────────────────────────
--  CONSTRUTOR
-- ──────────────────────────────────────────────────────────────

function Vehicles:__construct()
  vRP.Extension.__construct(self)
  self:log("vrp_vehicles_db carregado — integração com vrp_user_vehicles ativa")
end

-- ──────────────────────────────────────────────────────────────
--  API PÚBLICA (use em scripts externos)
-- ──────────────────────────────────────────────────────────────

-- Retorna todos os veículos de um usuário diretamente do banco (async).
-- cb(rows) — rows é uma lista de registros SQL.
function Vehicles:getUserVehicles(user_id, cb)
  db_loadVehicles(user_id, cb)
end

-- Adiciona ou atualiza um veículo no banco E no cdata do usuário online.
-- mods pode ser tabela Lua ou string JSON.
function Vehicles:addVehicle(user_id, model, plate, mods)
  local mods_json = modsToJson(mods)
  db_upsertVehicle(user_id, model, plate, 0, "", "", mods_json)

  -- Se o jogador estiver online, atualiza cdata imediatamente
  local user = self:_getUserByCid(user_id)
  if user then
    if not user.cdata.vehicles then user.cdata.vehicles = {} end
    user.cdata.vehicles[model] = user.cdata.vehicles[model] or 1
    -- salva placa e modificações no vehicle_state
    local vstate = {}
    if type(user.getVehicleState) == "function" then
      vstate = user:getVehicleState(model) or {}
    end
    vstate.plate       = plate
    vstate.customization = jsonToMods(mods_json)
    if user.vehicle_states then
      user.vehicle_states[model] = vstate
    end
  end
end

-- Remove veículo do banco e do cdata online.
function Vehicles:removeVehicle(user_id, model)
  db_removeVehicle(user_id, model)

  local user = self:_getUserByCid(user_id)
  if user and user.cdata.vehicles then
    user.cdata.vehicles[model] = nil
  end
end

-- Atualiza apenas as modificações de um veículo.
function Vehicles:setModifications(user_id, model, mods)
  local mods_json = modsToJson(mods)
  exports.oxmysql:execute(
    "UPDATE vrp_user_vehicles SET modifications = ? WHERE user_id = ? AND vehicle = ?",
    { mods_json, user_id, model }
  )

  local user = self:_getUserByCid(user_id)
  if user and user.vehicle_states and user.vehicle_states[model] then
    user.vehicle_states[model].customization = jsonToMods(mods_json)
  end
end

-- Atualiza a placa de um veículo.
function Vehicles:setPlate(user_id, model, plate)
  exports.oxmysql:execute(
    "UPDATE vrp_user_vehicles SET vehicle_plate = ? WHERE user_id = ? AND vehicle = ?",
    { plate, user_id, model }
  )

  local user = self:_getUserByCid(user_id)
  if user and user.vehicle_states and user.vehicle_states[model] then
    user.vehicle_states[model].plate = plate
  end
end

-- ──────────────────────────────────────────────────────────────
--  UTILITÁRIO INTERNO: busca user pelo cid (user_id do personagem)
-- ──────────────────────────────────────────────────────────────

function Vehicles:_getUserByCid(cid)
  for _, user in pairs(vRP.users or {}) do
    if user.cid == cid then return user end
  end
  return nil
end

-- ──────────────────────────────────────────────────────────────
--  EVENTOS vRP2
-- ──────────────────────────────────────────────────────────────

Vehicles.event = {}

-- Ao carregar personagem: puxa veículos do banco e injeta no cdata
function Vehicles.event:characterLoad(user)
  -- Garante que cdata.vehicles existe
  if not user.cdata.vehicles then
    user.cdata.vehicles = {}
  end

  -- Carrega veículos do banco de forma assíncrona
  db_loadVehicles(user.cid, function(rows)
    for _, row in ipairs(rows) do
      local model = row.vehicle

      -- Não sobrescreve veículos já carregados pelo cdata original
      -- (evita conflito com o sistema padrão do vRP2)
      if user.cdata.vehicles[model] == nil then
        -- 1 = na garagem, 0 = fora
        user.cdata.vehicles[model] = 1
      end

      -- Carrega modificações e placa no vehicle_state
      if user.vehicle_states then
        local vstate = user.vehicle_states[model] or {}
        vstate.plate         = row.vehicle_plate
        vstate.customization = jsonToMods(row.modifications)
        user.vehicle_states[model] = vstate
      end
    end
  end)
end

-- Ao descarregar personagem: salva tudo no banco
function Vehicles.event:characterUnload(user)
  if not user.cdata.vehicles then return end

  for model, state in pairs(user.cdata.vehicles) do
    -- Ignora veículos alugados (rented) — não persistir no banco como comprados
    local rented   = (user.cdata.rent_vehicles and user.cdata.rent_vehicles[model]) and 1 or 0
    local vstate   = user.vehicle_states and user.vehicle_states[model] or {}
    local mods_json = modsToJson(vstate.customization)
    local plate    = vstate.plate or ""

    db_upsertVehicle(user.cid, model, plate, rented, "", "", mods_json)
  end
end

-- Salva periódico (evento save do vRP2)
function Vehicles.event:save()
  for _, user in pairs(vRP.users or {}) do
    if user.cdata and user.cdata.vehicles then
      for model, _ in pairs(user.cdata.vehicles) do
        local rented    = (user.cdata.rent_vehicles and user.cdata.rent_vehicles[model]) and 1 or 0
        local vstate    = user.vehicle_states and user.vehicle_states[model] or {}
        local mods_json = modsToJson(vstate.customization)
        local plate     = vstate.plate or ""

        db_upsertVehicle(user.cid, model, plate, rented, "", "", mods_json)
      end
    end
  end
end

-- ──────────────────────────────────────────────────────────────
--  REGISTRO
-- ──────────────────────────────────────────────────────────────

vRP:registerExtension(Vehicles)