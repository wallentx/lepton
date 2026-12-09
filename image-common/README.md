Shared sources for all Lepton images
====================================

Everything in this directory is copied into the Android tree of every image
(`image-11`, `image-14`, ...) as `device/valve/lepton-common` by
`buildscripts/copy_vendored_projects.sh`, so code that builds against both
Android versions only needs to live here once. Each image's
`android_device_valve_lepton/device.mk` still decides which of these modules
end up in its image through `PRODUCT_PACKAGES`.

* `waitforprop`: waits for a system property to be set (to a given value),
  with an optional timeout. See `waitforprop --help`.
