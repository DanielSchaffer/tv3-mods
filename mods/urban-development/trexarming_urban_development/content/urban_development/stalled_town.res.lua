function data()
  return {
    type = "notification",
    data = {
      guiType = "Problem",
      label = _("Town Has Stopped Growing"),
      simUpdateScript = resolve("stalled_town.sim.script@updateData"),
      initiallyIgnoredType = false,
    },
  }
end
