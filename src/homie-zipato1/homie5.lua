--- Homie 5 device-profile mapping and wiring for the Zipato bridge.
--
-- Maps each `homie-zipato1.devices` catalog entry (by its `kind`) onto a
-- `homie5-device-profiles`-tagged child device, and builds/wires the
-- root+children `homie5.lua` device tree. Bidirectional: a settable
-- property's `execute` mirrors a remote Homie `/set` out to Zipato via the
-- `publish` callback passed to `M.new`; an incoming Zipato value is applied
-- through the `subscriptions` table this module returns, which the caller
-- registers against its own Zipato-listening MQTT client.
-- @copyright Copyright (c) 2023-2027 Thijs Schreijer
-- @author Thijs Schreijer
-- @license MIT, see `LICENSE.md`.

local Device = require "homie5.device"
local device_data = require "homie-zipato1.devices"

local TPL = device_data.templates

local M = {}


-- "noa-bedlamp-1" -> "Noa bedlamp 1", for a readable node/device `name`.
local function prettify(id)
  return id:sub(1, 1):upper() .. id:sub(2):gsub("%-", " ")
end


local function as_boolean(v)
  if type(v) == "boolean" then
    return v
  end
  return nil
end


local function as_number(v)
  return tonumber(v)
end


-- Works around a homie5 library quirk: `Property:update` skips the actual
-- value assignment (and publish) when the new value "looks the same" as
-- the current one, and for the `boolean` datatype specifically, its
-- equality check coerces a not-yet-set (`nil`) value to `false` before
-- comparing. That means a boolean retained property whose first real
-- value happens to be `false` would otherwise never actually register or
-- publish it -- this forces every boolean update through instead.
local function update_boolean(prop, value)
  return prop:update(value, true)
end


-- Registers `handler` for both the "currentValue" and the push "value"
-- topics for `uuid` -- Zipato publishes the same `{value=...}` payload
-- shape on both (see `devices.lua`'s `get_topic`/`update_topic` templates).
local function subscribe(ctx, uuid, handler)
  ctx.subscriptions[TPL.get_topic:format(uuid)] = handler
  ctx.subscriptions[TPL.update_topic:format(uuid)] = handler
end


-- Requests an initial value for `uuid` once connected. Only used for
-- channels this bridge can command, or whose value matters before the
-- first spontaneous Zipato update (switches, dimmers, the thermostat
-- setpoint) -- matches the previous bridge's behaviour; plain sensor
-- channels (multisensor, smart-plug consumption, thermostat temperature)
-- are left to Zipato's own spontaneous updates, same as before.
local function request(ctx, uuid)
  ctx.requests[TPL.get_cmd:format(uuid)] = "get"
end


-- Applies an incoming Zipato value to `prop`, coerced by `coerce`; logs and
-- ignores a value that fails coercion instead of raising.
local function apply(ctx, entry_id, label, prop, coerce, v)
  local value = coerce(v)
  if value == nil then
    ctx.device.logger:warn(
      "device '%s': bad %s value from Zipabox: %s", entry_id, label, tostring(v))
    return
  end
  prop:set(value)
end


local builders = {}


function builders.switch(entry, ctx)
  local uuid = entry.state
  local cmd_topic = TPL.set_cmd:format(uuid)
  local nodes = {
    power = {
      name = "Power",
      profile = { "homie-power-switch/1/0" },
      properties = {
        value = {
          name = "Value",
          settable = true,
          retained = true,
          datatype = "boolean",
          format = "off,on",
          execute = function(self, value, remote)
            if remote then
              ctx.publish(cmd_topic, tostring(value))
            end
            return update_boolean(self, value)
          end,
        },
      },
    },
  }

  subscribe(ctx, uuid, function(v)
    apply(ctx, entry.id, "power", nodes.power.properties.value, as_boolean, v)
  end)
  request(ctx, uuid)

  return { name = prettify(entry.id), profile = { "homie-power-switch/1/0" }, nodes = nodes }
end


builders["smart-plug"] = function(entry, ctx)
  local state_uuid = entry.state
  local consumption_uuid = entry["current-consumption"]
  local cmd_topic = TPL.set_cmd:format(state_uuid)
  local nodes = {
    power = {
      name = "Power",
      profile = { "homie-power-switch/1/0" },
      properties = {
        value = {
          name = "Value",
          settable = true,
          retained = true,
          datatype = "boolean",
          format = "off,on",
          execute = function(self, value, remote)
            if remote then
              ctx.publish(cmd_topic, tostring(value))
            end
            return update_boolean(self, value)
          end,
        },
      },
    },
    consumption = {
      name = "Consumption",
      profile = { "homie-sensor-power/1/0" },
      properties = {
        value = {
          name = "Value", settable = false, retained = true, datatype = "float", unit = "W",
        },
      },
    },
  }

  subscribe(ctx, state_uuid, function(v)
    apply(ctx, entry.id, "power", nodes.power.properties.value, as_boolean, v)
  end)
  request(ctx, state_uuid)
  subscribe(ctx, consumption_uuid, function(v)
    apply(ctx, entry.id, "consumption", nodes.consumption.properties.value, as_number, v)
  end)

  -- no device-level $profile: no existing homie5-device-profiles device
  -- profile combines a power-switch and a power-consumption sensor.
  return { name = prettify(entry.id), nodes = nodes }
end


function builders.dimmer(entry, ctx)
  local uuid = entry.level
  local cmd_topic = TPL.set_cmd:format(uuid)
  local last_value = 100 -- last nonzero level, to restore on power-on

  local nodes = {
    power = {
      name = "Power",
      profile = { "homie-power-switch/1/0" },
      properties = {
        value = {
          name = "Value",
          settable = true,
          retained = true,
          datatype = "boolean",
          format = "off,on",
          execute = function(self, value, remote)
            if remote then
              ctx.publish(cmd_topic, tostring(value and last_value or 0))
            end
            return update_boolean(self, value)
          end,
        },
      },
    },
    brightness = {
      name = "Brightness",
      profile = { "homie-level/1/0" },
      properties = {
        -- homie-light/1/0 requires brightness in 1:100 and independent of
        -- power -- but Zipato's dimmers have a single 0-100 level channel
        -- with no separate on/off bit, so publishing a nonzero level here
        -- necessarily also turns the light on if it was off. This is a
        -- real hardware limitation of this device, not a choice: the
        -- profile's "brightness must not affect power" rule cannot be
        -- fully honoured on top of it.
        value = {
          name = "Value",
          settable = true,
          retained = true,
          datatype = "float",
          unit = "%",
          format = "1:100",
          execute = function(self, value, remote)
            last_value = value
            if remote then
              ctx.publish(cmd_topic, tostring(value))
            end
            return self:update(value)
          end,
        },
      },
    },
  }

  subscribe(ctx, uuid, function(v)
    local level = as_number(v)
    if level == nil then
      ctx.device.logger:warn("device '%s': bad level value from Zipabox: %s", entry.id, tostring(v))
      return
    end
    if level == 0 then
      nodes.power.properties.value:set(false)
    else
      last_value = level
      nodes.power.properties.value:set(true)
      nodes.brightness.properties.value:set(level)
    end
  end)
  request(ctx, uuid)

  return { name = prettify(entry.id), profile = { "homie-light/1/0" }, nodes = nodes }
end


function builders.multisensor(entry, ctx)
  local nodes = {
    presence = {
      name = "Presence",
      profile = { "homie-sensor-presence/1/0" },
      properties = {
        value = {
          name = "Value",
          settable = false, retained = true, datatype = "boolean", format = "no-presence,presence",
          execute = function(self, value, remote)
            return update_boolean(self, value)
          end,
        },
      },
    },
    humidity = {
      name = "Humidity",
      profile = { "homie-sensor-humidity/1/0" },
      properties = {
        value = {
          name = "Value", settable = false, retained = true, datatype = "float", unit = "%",
        },
      },
    },
    light = {
      name = "Light",
      profile = { "homie-sensor-light/1/0" },
      properties = {
        value = {
          name = "Value", settable = false, retained = true, datatype = "float", unit = "lx",
        },
      },
    },
    temperature = {
      name = "Temperature",
      profile = { "homie-sensor-temperature/1/0" },
      properties = {
        value = {
          name = "Value", settable = false, retained = true, datatype = "float", unit = "°C",
        },
      },
    },
  }

  subscribe(ctx, entry.motion, function(v)
    apply(ctx, entry.id, "presence", nodes.presence.properties.value, as_boolean, v)
  end)
  subscribe(ctx, entry.humidity, function(v)
    apply(ctx, entry.id, "humidity", nodes.humidity.properties.value, as_number, v)
  end)
  subscribe(ctx, entry.luminance, function(v)
    apply(ctx, entry.id, "light", nodes.light.properties.value, as_number, v)
  end)
  subscribe(ctx, entry.temperature, function(v)
    apply(ctx, entry.id, "temperature", nodes.temperature.properties.value, as_number, v)
  end)

  return { name = prettify(entry.id), profile = { "homie-sensor/1/0" }, nodes = nodes }
end


function builders.thermostat(entry, ctx)
  local setpoint_cmd = TPL.set_cmd:format(entry.setpoint)

  local mode, temperature, heating -- assigned below; used by recompute_output

  -- homie-thermostat/1/0's output-switch has no real Zipato data source:
  -- this bridge only ever reads a Secure Thermostat's measured temperature
  -- and writes its setpoint, there is no separate "is it actually heating
  -- right now" signal to mirror. This heuristic (heating whenever the
  -- mode is "heat" and the room is below setpoint) is an approximation,
  -- not a measured actuation result; flagged as real-world feedback for
  -- the homie5-device-profiles thermostat profile this proves out.
  local function recompute_output()
    local measured = temperature.properties.value:get()
    local setpoint = heating.properties.setpoint:get()
    local is_heating = mode.properties.value:get() == "heat"
      and measured ~= nil and setpoint ~= nil and measured < setpoint
    update_boolean(heating.properties["output-switch"], not not is_heating)
  end

  local nodes = {
    -- Zipato gives no way to actually disable a Secure Thermostat's own
    -- heating control, so "off" here only gates this bridge's local
    -- output-switch reporting -- it does not stop the physical TRV from
    -- regulating against its own last-known setpoint. Documented
    -- limitation, not a bug.
    mode = {
      name = "Mode",
      properties = {
        value = {
          name = "Value",
          settable = true,
          retained = true,
          datatype = "enum",
          format = "off,heat",
          default = "heat",
          execute = function(self, value, remote)
            local ok, err = self:update(value)
            if ok then
              recompute_output()
            end
            return ok, err
          end,
        },
      },
    },
    temperature = {
      name = "Temperature",
      profile = { "homie-sensor-temperature/1/0" },
      properties = {
        value = {
          name = "Value",
          settable = false,
          retained = true,
          datatype = "float",
          unit = "°C",
          execute = function(self, value, remote)
            local ok, err = self:update(value)
            if ok then
              heating.properties.measured:set(value)
              recompute_output()
            end
            return ok, err
          end,
        },
      },
    },
    heating = {
      name = "Heating",
      profile = { "homie-regulator-switch/1/0" },
      properties = {
        setpoint = {
          name = "Setpoint",
          settable = true,
          retained = true,
          datatype = "float",
          unit = "°C",
          format = "0:30",
          default = 19,
          execute = function(self, value, remote)
            local ok, err = self:update(value)
            if ok then
              if remote then
                ctx.publish(setpoint_cmd, tostring(value))
              end
              recompute_output()
            end
            return ok, err
          end,
        },
        measured = {
          name = "Measured", settable = false, retained = true, datatype = "float", unit = "°C",
        },
        direction = {
          name = "Direction", settable = false, retained = true, datatype = "enum",
          format = "direct,reverse", default = "reverse",
        },
        ["output-switch"] = {
          name = "Output switch", settable = false, retained = true, datatype = "boolean",
          format = "idle,heating", default = false,
        },
      },
    },
  }
  mode, temperature, heating = nodes.mode, nodes.temperature, nodes.heating

  subscribe(ctx, entry.temperature, function(v)
    apply(ctx, entry.id, "temperature", nodes.temperature.properties.value, as_number, v)
  end)
  subscribe(ctx, entry.setpoint, function(v)
    apply(ctx, entry.id, "setpoint", nodes.heating.properties.setpoint, as_number, v)
  end)
  request(ctx, entry.setpoint)

  return { name = prettify(entry.id), profile = { "homie-thermostat/1/0" }, nodes = nodes }
end


--- Builds the root+children device tree and returns a wrapper exposing it.
-- Does not call `device:start()`, that remains the caller's responsibility.
-- @tparam table opts passed through to `Device.new` for the root device
-- (`uri`, `domain`, `id`, `name`, ...); mutated in place to add `homie`,
-- `children`, and a default `broker_state`.
-- @tparam function opts.publish `function(topic, payload)` used by settable
-- properties to mirror a remote `/set` out to the Zipato MQTT broker.
-- Consumed here, not passed on to `Device.new`.
-- @treturn table wrapper with fields `device`, `subscriptions` (MQTT topic
-- -> handler, to register against the Zipato-listening client) and
-- `requests` (Zipato `get_cmd` topic -> request payload, to publish once on
-- connect)
function M.new(opts)
  local publish = assert(opts.publish, "expected opts.publish(topic, payload) callback")
  opts.publish = nil

  opts.homie = "5.0"
  opts.nodes = opts.nodes or {} -- root device is bridge-only, no properties of its own
  local broker_state = opts.broker_state
  if broker_state == nil then
    broker_state = 3
  end
  opts.broker_state = broker_state

  local ctx = {
    publish = publish,
    subscriptions = {},
    requests = {},
  }

  local children = {}
  for _, entry in ipairs(device_data.devices) do
    local builder = assert(builders[entry.kind],
      ("devices.lua: unknown device kind '%s' for id '%s'"):format(tostring(entry.kind), entry.id))
    local child_opts = builder(entry, ctx)
    child_opts.homie = "5.0"
    child_opts.broker_state = broker_state
    children[entry.id] = child_opts
  end
  opts.children = children

  ctx.device = Device.new(opts)

  return {
    device = ctx.device,
    subscriptions = ctx.subscriptions,
    requests = ctx.requests,
  }
end


return M
