# CHANGELOG

#### Releasing new versions

- create a release branch
- update the changelog below
- update version and copyright-years in `./LICENSE` and `./src/homie-zipato1/init.lua` (in doc-comments
  header, and in module constants)
- create a new rockspec and update the version inside the new rockspec:<br/>
  `cp homie-zipato1-scm-1.rockspec ./rockspecs/homie-zipato1-X.Y.Z-1.rockspec`
- test: run `make test` and `make lint`
- clean and render the docs: run `make clean` and `make docs`
- commit the changes as `release X.Y.Z`
- push the commit, and create a release PR
- after merging tag the release commit with `X.Y.Z`
- upload to LuaRocks:<br/>
  `luarocks upload ./rockspecs/homie-zipato1-X.Y.Z-1.rockspec --api-key=ABCDEFGH`
- test the newly created rock:<br/>
  `luarocks install homie-zipato1`

### Version 2.0.0, unreleased

- breaking: ported from Homie 4 to Homie 5, using the `nl.thijsschreijer.profiles`
  device profiles (`homie5.lua` directly, the old `homie` v4 dependency is gone)
- breaking: removed the hand-rolled Home Assistant MQTT auto-discovery support.
  This is a deliberate removal, not an oversight -- a generic, profile-driven HASS
  exporter (scanning any Homie 5 tree for known profiles) is planned as its own,
  separate project instead of being hand-rolled per device type in this bridge
- restructured `devices.lua` into a flat, `kind`-tagged catalog (see
  `src/homie-zipato1/devices.lua`'s own header comment)
- double-relay Z-Wave modules (Fibaro FGS-222, ZMNHBDx Flush 2 Relays Module) are
  now 2 separate child devices instead of 2 nodes on one device, matching their
  real-world shape (2 independently switched things)
- thermostats are implemented against `homie5-device-profiles`' still-unmerged
  draft `homie-thermostat/1/0` profile (heating-only; these Secure Thermostats
  have no cooling/mode hardware); feedback from this bridge will be fed back into
  that profile
- requires `homie5 >= 0.2.4`: a retained boolean property with no `default`
  could silently never register its first value if that value was `false`
  (fixed upstream in `homie5` 0.2.4, reported as
  [Tieske/homie5.lua#34](https://github.com/Tieske/homie5.lua/issues/34));
  this bridge no longer works around it itself
- smart-plugs now advertise both `homie-power-switch/1/0` and `homie-sensor/1/0`
  at the device level, instead of no device-level profile at all -- the
  `$profile` mechanism already supports a device carrying multiple device
  profiles at once, this bridge just wasn't using it

### Version 0.1.0, released 01-Jan-2022

- initial release
