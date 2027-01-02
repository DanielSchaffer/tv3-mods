-- THROWAWAY (branch road-lock-test), ENGINE: way 3. At load, marks the plain country road templates as locked from the start.
local record RoadFlag
  postRunFn : function(captureParams : any)
end
local M : RoadFlag = {}

M.postRunFn = function(_captureParams : any)
  local flagged = 0
  for _, name in pairs(api.res.streetTemplateRep.getAll()) do
    local id = api.res.streetTemplateRep.find(name)
    if id ~= -1 then
      local t = api.res.streetTemplateRep.get(id)
      if t.country and t.simBuildable then
        t.initiallyLocked = true
        flagged = flagged + 1
      end
    end
  end
  print("ROADTEST way3 flag set at load on " .. flagged .. " country road templates")
end

return M
