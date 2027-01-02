local bc = require "busted-copas"
local FakeBroker4 = require "busted-luamqttt.fake_broker4"
local connect = require "busted-luamqttt.connect"


describe("homie-zipato1.homie5", function()

  local homie5_module
  local broker


  before_each(function()
    homie5_module = require "homie-zipato1.homie5"
    broker = FakeBroker4.new()
  end)


  after_each(function()
    broker:stop()
  end)


  local function new_bridge(published)
    return homie5_module.new {
      id = "zipabox-homie",
      name = "Test Zipabox",
      uri = "fake-broker",
      connector = broker:connector(),
      broker_state = 0.05, -- restore not under test here; keep start() fast
      publish = function(topic, payload)
        published[#published + 1] = { topic = topic, payload = payload }
      end,
    }
  end



  describe("new()", function()

    it("builds one child device per devices.lua entry", function()
      local device_data = require "homie-zipato1.devices"
      local bridge = new_bridge({})

      local count = 0
      for _ in pairs(bridge.device.children) do
        count = count + 1
      end
      assert.equals(#device_data.devices, count)
    end)


    it("tags a plain switch with the homie-power-switch/1/0 profile", function()
      local bridge = new_bridge({})
      local child = bridge.device.children["thuis-stand"]

      assert.same({ "homie-power-switch/1/0" }, child.profile)
      assert.same({ "homie-power-switch/1/0" }, child.nodes.power.profile)
      assert.equals("boolean", child.nodes.power.properties.value.datatype)
      assert.equals("off,on", child.nodes.power.properties.value.format)
    end)


    it("tags a multisensor with the homie-sensor/1/0 profile and 4 nodes", function()
      local bridge = new_bridge({})
      local child = bridge.device.children["sensor-overloop"]

      assert.same({ "homie-sensor/1/0" }, child.profile)
      assert.is.table(child.nodes.presence)
      assert.is.table(child.nodes.humidity)
      assert.is.table(child.nodes.light)
      assert.is.table(child.nodes.temperature)
    end)


    it("tags a dimmer with homie-light/1/0, power + brightness nodes", function()
      local bridge = new_bridge({})
      local child = bridge.device.children["garderobe-spots"]

      assert.same({ "homie-light/1/0" }, child.profile)
      assert.equals("1:100", child.nodes.brightness.properties.value.format)
      assert.equals("%", child.nodes.brightness.properties.value.unit)
    end)


    it("tags a thermostat with homie-thermostat/1/0, mode/temperature/heating nodes", function()
      local bridge = new_bridge({})
      local child = bridge.device.children["thermostaat-ellen"]

      assert.same({ "homie-thermostat/1/0" }, child.profile)
      assert.same({ "homie-regulator-switch/1/0" }, child.nodes.heating.profile)
      assert.equals("reverse", child.nodes.heating.properties.direction.default)
    end)


    it("tags a smart-plug with both homie-power-switch/1/0 and homie-sensor/1/0", function()
      local bridge = new_bridge({})
      local child = bridge.device.children["tv-chillroom"]

      assert.same({ "homie-power-switch/1/0", "homie-sensor/1/0" }, child.profile)
      assert.same({ "homie-power-switch/1/0" }, child.nodes.power.profile)
      assert.same({ "homie-sensor-power/1/0" }, child.nodes.consumption.profile)
      assert.equals("W", child.nodes.consumption.properties.value.unit)
    end)

  end)



  describe("Zipato -> Homie updates", function()

    local device_data


    before_each(function()
      device_data = require "homie-zipato1.devices"
    end)


    local function find(id)
      for _, entry in ipairs(device_data.devices) do
        if entry.id == id then return entry end
      end
      error("no such device id: " .. id)
    end


    it("applies a switch update, even when the first value is false", function()
      local bridge = new_bridge({})
      local entry = find("thuis-stand")
      local child = bridge.device.children[entry.id]

      assert.is_nil(child.nodes.power.properties.value:get())
      bridge.subscriptions[device_data.templates.update_topic:format(entry.state)](false)
      assert.is_false(child.nodes.power.properties.value:get())
    end)


    it("ignores a malformed switch value and logs a warning instead of raising", function()
      local bridge = new_bridge({})
      local entry = find("thuis-stand")
      local child = bridge.device.children[entry.id]

      local topic = device_data.templates.update_topic:format(entry.state)
      assert.has_no.errors(function()
        bridge.subscriptions[topic]("not-a-boolean")
      end)
      assert.is_nil(child.nodes.power.properties.value:get())
    end)


    it("turns a dimmer off (power=false) without touching brightness, on level=0", function()
      local bridge = new_bridge({})
      local entry = find("garderobe-spots")
      local child = bridge.device.children[entry.id]
      local topic = device_data.templates.update_topic:format(entry.level)

      bridge.subscriptions[topic](60)
      assert.is_true(child.nodes.power.properties.value:get())
      assert.equals(60, child.nodes.brightness.properties.value:get())

      bridge.subscriptions[topic](0)
      assert.is_false(child.nodes.power.properties.value:get())
      assert.equals(60, child.nodes.brightness.properties.value:get()) -- unchanged
    end)


    it("mirrors all 4 multisensor values onto their own nodes", function()
      local bridge = new_bridge({})
      local entry = find("sensor-overloop")
      local child = bridge.device.children[entry.id]

      bridge.subscriptions[device_data.templates.update_topic:format(entry.motion)](true)
      bridge.subscriptions[device_data.templates.update_topic:format(entry.humidity)]("55.5")
      bridge.subscriptions[device_data.templates.update_topic:format(entry.luminance)]("120")
      bridge.subscriptions[device_data.templates.update_topic:format(entry.temperature)]("21.3")

      assert.is_true(child.nodes.presence.properties.value:get())
      assert.equals(55.5, child.nodes.humidity.properties.value:get())
      assert.equals(120, child.nodes.light.properties.value:get())
      assert.equals(21.3, child.nodes.temperature.properties.value:get())
    end)


    it("mirrors a thermostat's temperature into heating.measured, and recomputes output", function()
      local bridge = new_bridge({})
      local entry = find("thermostaat-ellen")
      local child = bridge.device.children[entry.id]

      bridge.subscriptions[device_data.templates.update_topic:format(entry.temperature)](18)
      bridge.subscriptions[device_data.templates.update_topic:format(entry.setpoint)](20)

      assert.equals(18, child.nodes.heating.properties.measured:get())
      -- mode defaults to "heat" only once device:start() runs its init
      -- sequence (not exercised in this describe block); until then
      -- output-switch must still resolve to a real boolean, never nil.
      assert.is_false(child.nodes.heating.properties["output-switch"]:get())

      child.nodes.mode.properties.value:set("heat")
      assert.is_true(child.nodes.heating.properties["output-switch"]:get())

      bridge.subscriptions[device_data.templates.update_topic:format(entry.temperature)](25)
      assert.is_false(child.nodes.heating.properties["output-switch"]:get())
    end)

  end)



  describe("Homie -> Zipato (remote /set)", function()

    it("forwards a remote switch set to Zipato via the publish callback", bc.timeout(3, function()
      local published = {}
      local bridge = new_bridge(published)
      bridge.device:start()
      bc.wait(function() return bridge.device:get_state() == "ready" end)

      local controller = connect(broker, "controller")
      controller:publish{ topic = "homie/5/thuis-stand/power/value/set", payload = "true" }

      bc.wait(function() return #published > 0 end)
      assert.equals(1, #published)
      assert.matches("a65920ad%-3d23%-4048%-b1b7%-f427d3025394", published[1].topic)
      assert.equals("true", published[1].payload)
    end))


    it("restores the dimmer's last non-zero level when switched back on remotely",
       bc.timeout(3, function()
      local published = {}
      local bridge = new_bridge(published)
      bridge.device:start()
      bc.wait(function() return bridge.device:get_state() == "ready" end)

      local device_data = require "homie-zipato1.devices"
      local entry
      for _, e in ipairs(device_data.devices) do
        if e.id == "garderobe-spots" then entry = e end
      end
      local topic = device_data.templates.update_topic:format(entry.level)
      bridge.subscriptions[topic](75) -- a prior non-zero level, as if Zipato reported it

      local controller = connect(broker, "controller")
      controller:publish{
        topic = "homie/5/garderobe-spots/power/value/set", payload = "true",
      }

      bc.wait(function() return #published > 0 end)
      assert.equals("75", published[#published].payload)
    end))

  end)

end)
