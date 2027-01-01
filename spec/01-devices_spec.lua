describe("homie-zipato1.devices", function()

  local device_data


  before_each(function()
    device_data = require "homie-zipato1.devices"
  end)



  it("loads and decodes without error", function()
    assert.is.table(device_data)
    assert.is.table(device_data.templates)
    assert.is.table(device_data.devices)
  end)


  it("has all 4 Zipato MQTT topic templates", function()
    assert.is.string(device_data.templates.set_cmd)
    assert.is.string(device_data.templates.get_cmd)
    assert.is.string(device_data.templates.get_topic)
    assert.is.string(device_data.templates.update_topic)
  end)



  describe("each entry", function()

    local known_kinds = {
      switch = true,
      dimmer = true,
      multisensor = true,
      ["smart-plug"] = true,
      thermostat = true,
    }


    it("has a non-empty id and a known kind", function()
      for _, entry in ipairs(device_data.devices) do
        assert.is.string(entry.id)
        assert.is_true(#entry.id > 0)
        assert.is_true(known_kinds[entry.kind] ~= nil,
          ("entry '%s' has unknown kind '%s'"):format(entry.id, tostring(entry.kind)))
      end
    end)


    it("has a unique id", function()
      local seen = {}
      for _, entry in ipairs(device_data.devices) do
        assert.is_nil(seen[entry.id], ("duplicate id: '%s'"):format(entry.id))
        seen[entry.id] = true
      end
    end)

  end)



  describe("double-relay modules", function()

    it("links each 'module' pair to exactly 2 switch entries", function()
      local by_module = {}
      for _, entry in ipairs(device_data.devices) do
        if entry.module then
          by_module[entry.module] = (by_module[entry.module] or 0) + 1
          assert.equals("switch", entry.kind,
            ("module '%s' entry '%s' is not a switch"):format(entry.module, entry.id))
        end
      end

      assert.is_true(next(by_module) ~= nil, "expected at least one module-linked pair")
      for module, count in pairs(by_module) do
        assert.equals(2, count, ("module '%s' has %d entries, expected 2"):format(module, count))
      end
    end)

  end)

end)
