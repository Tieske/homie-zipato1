#!/usr/bin/env lua

--- CLI script to bridge between a fixed set of Zipato devices and Homie 5.
-- The devices, and their `homie5-device-profiles` mapping, are hardcoded in
-- `homie-zipato1.devices` / `homie-zipato1.homie5`.
-- @script homie-zipato.lua
-- @usage
-- export HOMIE_MQTT_URI="mqtt://synology:1883"   # default: "mqtt://synology:1883"
-- export HOMIE_DOMAIN="homie"                    # default: "homie"
-- export HOMIE_DEVICE_ID="zipabox-homie"         # default: "zipabox-homie"
-- export HOMIE_LOG_LOGLEVEL="info"               # default: "INFO"
--
-- homie-zipato

require "logging"
local copas = require "copas"
require("logging.rsyslog").copas() -- ensure copas, if rsyslog is used
local log = assert(require("logging.envconfig").set_default_logger("HOMIE_LOG"))

local mqtt_client = require "mqtt.client"
local mqtt_utils = require "homie5.utils"
local json = require("cjson.safe").new()

local bridge_module = require "homie-zipato1.homie5"

local MQTT_URI = os.getenv("HOMIE_MQTT_URI") or "mqtt://synology:1883"
local DOMAIN = os.getenv("HOMIE_DOMAIN") or "homie"
local HOMIE_DEVICE_ID = os.getenv("HOMIE_DEVICE_ID") or "zipabox-homie"


local zipabox_client -- mqtt client, forward declaration, will be created later

local bridge = bridge_module.new {
  uri = MQTT_URI,
  domain = DOMAIN,
  id = HOMIE_DEVICE_ID,
  name = "Zipato Zipabox",
  publish = function(topic, payload)
    local ok, err = zipabox_client:publish {
      topic = topic,
      payload = payload,
      qos = 1,
      retain = false,
    }
    if not ok then
      log:error("Error sending command to Zipabox: %s", err)
    end
  end,
}


-- create the MQTT client to interact with the Zipabox

do
  local first_connect = true

  zipabox_client = mqtt_client.create {
    uri = MQTT_URI,
    id = "zipabox-listener",
    clean = "first",
    keep_alive = 60,
    reconnect = 30,
    version = mqtt_client.v311,
  }

  zipabox_client:on {
    connect = function(pck, self)
      if pck.rc ~= 0 then
        return -- connection failed
      end
      -- succesfully connected
      if not first_connect then
        log:info("Zipabox-listener re-connected to MQTT broker")
        return
      end
      first_connect = false
      log:info("Zipabox-listener connected to MQTT broker")

      -- subscribe to all topics
      local ok, err = mqtt_utils.subscribe_topics(zipabox_client, bridge.subscriptions, false, 60)
      if not ok then
        log:fatal("failed to subscribe to Zipabox-topics: %s", err)
        os.exit(1)
      end

      -- request all values
      local req_count = 0
      for topic, payload in pairs(bridge.requests) do
        req_count = req_count + 1
        repeat
          local ok, err = zipabox_client:publish {
            topic = topic,
            payload = payload,
            qos = 1,
            retain = false,
          }
          if not ok then
            log:error("Error sending request to Zipabox: %s, retrying in 5 seconds", err)
            copas.pause(5)
          end
        until ok
      end
      log:info("Zipabox-listener requested %d values", req_count)

    end,


    message = function(msg, self)
      -- handle received message
      self:acknowledge(msg)

      -- Every Zipato payload has the same shape, {value=...}: decode once
      -- and hand the mapping module's handler just the raw value.
      local value
      if msg.payload then
        local decoded = json.decode(msg.payload)
        if decoded then
          value = decoded.value
        end
      end

      local handler = bridge.subscriptions[msg.topic]
      if handler then
        handler(value)
      else
        log:warn("unknown MQTT message received: %s", msg.topic)
      end
    end,
  }
end


copas(function()
  log:info("starting Zipabox mqtt client")
  require("mqtt.loop").add(zipabox_client)
  log:info("Waiting for Zipabox data to come in")
  copas.sleep(15)
  log:info("starting Zipabox Homie device")
  bridge.device:start()
end)
