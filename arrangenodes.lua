local comp = fusion:GetCurrentComp()
local flow = comp.CurrentFrame.FlowView
local selectedNodes = comp:GetToolList(true)

if not selectedNodes or #selectedNodes == 0 then
    print("Please select the messy nodes first!")
    return
end

-- ============================================================================
-- 1. ASK THE USER FOR SETTINGS (The Prompt)
-- ============================================================================
local prompt = comp:AskUser("Layout Configuration", {
    {"FlowDir", "Dropdown", Name = "Flow Direction", Options = {"Vertical (Spine Down, Layers Left)", "Horizontal (Spine Left, Layers Top)"}, Default = "Vertical (Spine Down, Layers Left)"},
    {"GapX", "Text", Name = "Horizontal Gap (X):", Default = "2.0"},
    {"GapY", "Text", Name = "Vertical Gap (Y):", Default = "0.5"},
    {"TileH", "Text", Name = "Tile Picture Height:", Default = "2.5"}
})

if prompt == nil then
    print("Layout cancelled by user.")
    return
end

local userGapX = tonumber(prompt.GapX) or 2.0
local userGapY = tonumber(prompt.GapY) or 0.5
local userTileHeight = tonumber(prompt.TileH) or 2.5


-- ============================================================================
-- VERTICAL LAYOUT FUNCTION
-- ============================================================================
local function VerticalLayout(gapX, gapY, tileHeight)

    local function GetNodeHeight(tool)
        local isTile = false
        local id = tool.ID

        if id == "Loader" or id == "MediaIn" or id == "TextPlus" or 
           id == "Text3D" or id == "Background" or id == "FastNoise" then
            isTile = true
        end

        local success, settings = pcall(function() return tool:SaveSettings() end)
        if success and settings and settings.Tools then
            local toolData = settings.Tools[tool.Name]
            if not toolData then
                for _, v in pairs(settings.Tools) do toolData = v; break end
            end
            if toolData and toolData.ViewInfo and toolData.ViewInfo.OperatorInfo then
                local showPic = toolData.ViewInfo.OperatorInfo.ShowPicture
                if showPic == true then isTile = true
                elseif showPic == false then isTile = false end
            end
        end

        return isTile and tileHeight or 1.0
    end

    local selectedSet = {}
    for i, tool in ipairs(selectedNodes) do selectedSet[tool] = true end

    -- STRICT CONNECTION PARSER
    local function GetConnections(tool)
        local bg, mask, main
        local fgs = {}
        
        if tool.Background then bg = tool.Background:GetConnectedOutput() end
        if tool.EffectMask then mask = tool.EffectMask:GetConnectedOutput() end
        if tool.Input then main = tool.Input:GetConnectedOutput() end

        if bg then bg = bg:GetTool() end
        if mask then mask = mask:GetTool() end
        if main then main = main:GetTool() end

        local inputs = tool:GetInputList()
        if inputs then
            for _, inp in pairs(inputs) do
                local out = inp:GetConnectedOutput()
                if out then
                    local id = inp.ID
                    if string.find(id, "Foreground") then
                        table.insert(fgs, {tool = out:GetTool(), id = id})
                    end
                end
            end
        end

        table.sort(fgs, function(a, b)
            local numA = tonumber(a.id:match("%d+")) or 0
            local numB = tonumber(b.id:match("%d+")) or 0
            if numA == numB then return a.id < b.id end
            return numA < numB
        end)
        
        local sortedFgs = {}
        for _, v in ipairs(fgs) do
            if selectedSet[v.tool] then table.insert(sortedFgs, v.tool) end
        end

        if not bg and #sortedFgs == 0 and not main and inputs then
            for _, inp in pairs(inputs) do
                if inp:GetConnectedOutput() and inp.ID ~= "EffectMask" and not string.find(inp.ID, "Foreground") and inp.ID ~= "Background" then
                    main = inp:GetConnectedOutput():GetTool()
                    break
                end
            end
        end

        if bg and not selectedSet[bg] then bg = nil end
        if mask and not selectedSet[mask] then mask = nil end
        if main and not selectedSet[main] then main = nil end

        return bg, sortedFgs, mask, main
    end

    local notRoots = {}
    for i, tool in ipairs(selectedNodes) do
        local bg, fgs, mask, main = GetConnections(tool)
        if bg then notRoots[bg] = true end
        for _, fg in ipairs(fgs) do notRoots[fg] = true end
        if mask then notRoots[mask] = true end
        if main then notRoots[main] = true end
    end

    local roots = {}
    for i, tool in ipairs(selectedNodes) do
        if not notRoots[tool] then table.insert(roots, tool) end
    end
    if #roots == 0 then table.insert(roots, selectedNodes[1]) end

    flow:QueueSetPos()

    local current_root_x = nil
    local current_root_y = nil

    for idx, root in ipairs(roots) do
        if not current_root_x then
            current_root_x, current_root_y = flow:GetPos(root)
            current_root_x = math.floor(current_root_x + 0.5)
            current_root_y = math.floor(current_root_y + 0.5)
        end

        local logical_nodes = {}
        local min_x, max_x, min_y, max_y = 0, 0, 0, 0

        -- GRID ROUTING
        local function MapTree(tool, lx, ly, direction)
            if logical_nodes[tool] then return ly end
            
            logical_nodes[tool] = {lx = lx, ly = ly, dir = direction}
            
            if lx < min_x then min_x = lx end
            if lx > max_x then max_x = lx end
            if ly < min_y then min_y = ly end
            if ly > max_y then max_y = ly end
            
            local bg, fgs, mask, main = GetConnections(tool)
            local highest_ly = ly
            
            -- Route Horizontal Branches First (Stack layers vertically downward in the layers column)
            if #fgs > 0 then 
                local current_ly = ly
                for i = 1, #fgs do
                    local fg = fgs[i]
                    local f_high = MapTree(fg, lx - 1, current_ly, "VERTICAL")
                    if f_high < highest_ly then highest_ly = f_high end
                    current_ly = max_y + 1 
                end
            end
            
            if main and direction ~= "VERTICAL" and direction ~= "ROOT" then
                local d = direction
                local nx = (d == "HORIZONTAL") and (min_x - 1) or (max_x + 1)
                local m_high = MapTree(main, nx, ly, d)
                if m_high < highest_ly then highest_ly = m_high end
            end
            
            -- Route Spines and Straight Masks
            local spine_ly = highest_ly - 1
            
            if mask then 
                local has_spine = bg or (main and (direction == "VERTICAL" or direction == "ROOT"))
                local m_lx = has_spine and (lx + 1) or lx
                local m_high = MapTree(mask, m_lx, spine_ly, "VERTICAL")
                if m_high < highest_ly then highest_ly = m_high end
            end

            if bg then
                local b_high = MapTree(bg, lx, spine_ly, "VERTICAL")
                if b_high < highest_ly then highest_ly = b_high end
            end
            
            if main and (direction == "VERTICAL" or direction == "ROOT") then
                local m_high = MapTree(main, lx, spine_ly, "VERTICAL")
                if m_high < highest_ly then highest_ly = m_high end
            end
            
            return highest_ly
        end

        MapTree(root, 0, 0, "ROOT")

        for tool, pos in pairs(logical_nodes) do
            local bg, fgs, mask, main = GetConnections(tool)
            if not bg and #fgs == 0 and not main then
                if pos.dir == "HORIZONTAL" then pos.lx = min_x    
                elseif pos.dir == "HORIZONTAL_RIGHT" then pos.lx = max_x end
            end
        end

        local row_heights = {}
        for y = min_y, max_y do row_heights[y] = 0 end
        
        for tool, pos in pairs(logical_nodes) do
            local h = GetNodeHeight(tool)
            if h > row_heights[pos.ly] then row_heights[pos.ly] = h end
        end

        local phys_y = {}
        phys_y[0] = current_root_y
        local padY = gapY
        
        -- Map physical coordinates upwards
        for y = -1, min_y, -1 do
            local prev_h = row_heights[y+1]
            local curr_h = row_heights[y]
            local dist = (prev_h / 2) + padY + (curr_h / 2)
            phys_y[y] = phys_y[y+1] - dist
        end

        -- Map physical coordinates downwards (required for vertically-stacked MultiMerge layers)
        for y = 1, max_y do
            local prev_h = row_heights[y-1]
            local curr_h = row_heights[y]
            local dist = (prev_h / 2) + padY + (curr_h / 2)
            phys_y[y] = phys_y[y-1] + dist
        end

        local phys_x = {}
        phys_x[0] = current_root_x
        
        for x = -1, min_x, -1 do phys_x[x] = phys_x[x+1] - gapX end
        for x = 1, max_x do phys_x[x] = phys_x[x-1] + gapX end

        for tool, pos in pairs(logical_nodes) do
            flow:QueueSetPos(tool, phys_x[pos.lx], phys_y[pos.ly])
        end

        current_root_x = current_root_x + ((max_x - min_x) * gapX) + 4.0
    end

    flow:FlushSetPosQueue()
    print("Vertical Layout Applied successfully!")
end


-- ============================================================================
-- HORIZONTAL LAYOUT FUNCTION
-- ============================================================================
local function HorizontalLayout(gapX, gapY, tileHeight)

    local function GetNodeHeight(tool)
        local isTile = false
        local id = tool.ID

        if id == "Loader" or id == "MediaIn" or id == "TextPlus" or 
           id == "Text3D" or id == "Background" or id == "FastNoise" then
            isTile = true
        end

        local success, settings = pcall(function() return tool:SaveSettings() end)
        if success and settings and settings.Tools then
            local toolData = settings.Tools[tool.Name]
            if not toolData then
                for _, v in pairs(settings.Tools) do toolData = v; break end
            end
            if toolData and toolData.ViewInfo and toolData.ViewInfo.OperatorInfo then
                local showPic = toolData.ViewInfo.OperatorInfo.ShowPicture
                if showPic == true then isTile = true
                elseif showPic == false then isTile = false end
            end
        end

        return isTile and tileHeight or 1.0
    end

    local selectedSet = {}
    for i, tool in ipairs(selectedNodes) do selectedSet[tool] = true end

    -- STRICT CONNECTION PARSER 
    local function GetConnections(tool)
        local bg, mask, main
        local fgs = {}
        
        if tool.Background then bg = tool.Background:GetConnectedOutput() end
        if tool.EffectMask then mask = tool.EffectMask:GetConnectedOutput() end
        if tool.Input then main = tool.Input:GetConnectedOutput() end

        if bg then bg = bg:GetTool() end
        if mask then mask = mask:GetTool() end
        if main then main = main:GetTool() end

        local inputs = tool:GetInputList()
        if inputs then
            for _, inp in pairs(inputs) do
                local out = inp:GetConnectedOutput()
                if out then
                    local id = inp.ID
                    if string.find(id, "Foreground") then
                        table.insert(fgs, {tool = out:GetTool(), id = id})
                    end
                end
            end
        end

        table.sort(fgs, function(a, b)
            local numA = tonumber(a.id:match("%d+")) or 0
            local numB = tonumber(b.id:match("%d+")) or 0
            if numA == numB then return a.id < b.id end
            return numA < numB
        end)
        
        local sortedFgs = {}
        for _, v in ipairs(fgs) do
            if selectedSet[v.tool] then table.insert(sortedFgs, v.tool) end
        end

        if not bg and #sortedFgs == 0 and not main and inputs then
            for _, inp in pairs(inputs) do
                if inp:GetConnectedOutput() and inp.ID ~= "EffectMask" and not string.find(inp.ID, "Foreground") and inp.ID ~= "Background" then
                    main = inp:GetConnectedOutput():GetTool()
                    break
                end
            end
        end

        if bg and not selectedSet[bg] then bg = nil end
        if mask and not selectedSet[mask] then mask = nil end
        if main and not selectedSet[main] then main = nil end

        return bg, sortedFgs, mask, main
    end

    local notRoots = {}
    for i, tool in ipairs(selectedNodes) do
        local bg, fgs, mask, main = GetConnections(tool)
        if bg then notRoots[bg] = true end
        for _, fg in ipairs(fgs) do notRoots[fg] = true end
        if mask then notRoots[mask] = true end
        if main then notRoots[main] = true end
    end

    local roots = {}
    for i, tool in ipairs(selectedNodes) do
        if not notRoots[tool] then table.insert(roots, tool) end
    end
    if #roots == 0 then table.insert(roots, selectedNodes[1]) end

    flow:QueueSetPos()

    local current_root_x = nil
    local current_root_y = nil

    for idx, root in ipairs(roots) do
        if not current_root_x then
            current_root_x, current_root_y = flow:GetPos(root)
            current_root_x = math.floor(current_root_x + 0.5)
            current_root_y = math.floor(current_root_y + 0.5)
        end

        local logical_nodes = {}
        local min_x, max_x, min_y, max_y = 0, 0, 0, 0

        -- GRID ROUTING
        local function MapTree(tool, lx, ly, direction)
            if logical_nodes[tool] then return lx end
            
            logical_nodes[tool] = {lx = lx, ly = ly, dir = direction}
            
            if lx < min_x then min_x = lx end
            if lx > max_x then max_x = lx end
            if ly < min_y then min_y = ly end
            if ly > max_y then max_y = ly end
            
            local bg, fgs, mask, main = GetConnections(tool)
            local lowest_lx = lx
            
            -- Route Horizontal Branches (Fan next layer further left on the top row)
            if #fgs > 0 then 
                local current_lx = lx
                for i = 1, #fgs do
                    local fg = fgs[i]
                    local f_left = MapTree(fg, current_lx, ly - 1, "HORIZONTAL_SPINE")
                    if f_left < lowest_lx then lowest_lx = f_left end
                    current_lx = min_x - 1 
                end
            end
            
            if main and direction ~= "HORIZONTAL_SPINE" and direction ~= "ROOT" then
                local d = direction
                local ny = (d == "VERTICAL_BRANCH") and (min_y - 1) or (max_y + 1)
                local m_left = MapTree(main, lx, ny, d)
                if m_left < lowest_lx then lowest_lx = m_left end
            end
            
            -- Route Horizontal Spines and Masks
            local spine_lx = lowest_lx - 1
            
            if mask then 
                local has_spine = bg or (main and (direction == "HORIZONTAL_SPINE" or direction == "ROOT"))
                local m_ly = has_spine and (ly + 1) or ly
                local m_left = MapTree(mask, spine_lx, m_ly, "HORIZONTAL_SPINE")
                if m_left < lowest_lx then lowest_lx = m_left end
            end

            if bg then
                local b_left = MapTree(bg, spine_lx, ly, "HORIZONTAL_SPINE")
                if b_left < lowest_lx then lowest_lx = b_left end
            end
            if main and (direction == "HORIZONTAL_SPINE" or direction == "ROOT") then
                local m_left = MapTree(main, spine_lx, ly, "HORIZONTAL_SPINE")
                if m_left < lowest_lx then lowest_lx = m_left end
            end
            
            return lowest_lx
        end

        MapTree(root, 0, 0, "ROOT")

        for tool, pos in pairs(logical_nodes) do
            local bg, fgs, mask, main = GetConnections(tool)
            if not bg and #fgs == 0 and not main then
                if pos.dir == "VERTICAL_BRANCH" then pos.ly = min_y     
                elseif pos.dir == "VERTICAL_BRANCH_DOWN" then pos.ly = max_y end
            end
        end

        local row_heights = {}
        for y = min_y, max_y do row_heights[y] = 0 end
        
        for tool, pos in pairs(logical_nodes) do
            local h = GetNodeHeight(tool)
            if h > row_heights[pos.ly] then row_heights[pos.ly] = h end
        end

        local phys_x = {}
        phys_x[0] = current_root_x
        
        for x = -1, min_x, -1 do phys_x[x] = phys_x[x+1] - gapX end
        for x = 1, max_x do phys_x[x] = phys_x[x-1] + gapX end

        local phys_y = {}
        phys_y[0] = current_root_y
        
        for y = -1, min_y, -1 do
            local prev_h = row_heights[y+1]
            local curr_h = row_heights[y]
            local dist = (prev_h / 2) + gapY + (curr_h / 2)
            phys_y[y] = phys_y[y+1] - dist
        end
        for y = 1, max_y do
            local prev_h = row_heights[y-1]
            local curr_h = row_heights[y]
            local dist = (prev_h / 2) + gapY + (curr_h / 2)
            phys_y[y] = phys_y[y-1] + dist
        end

        for tool, pos in pairs(logical_nodes) do
            flow:QueueSetPos(tool, phys_x[pos.lx], phys_y[pos.ly])
        end

        current_root_y = current_root_y + ((max_y - min_y) * 2.0) + 4.0
    end

    flow:FlushSetPosQueue()
    print("Horizontal Layout Applied successfully!")
end

-- ============================================================================
-- 2. CONTROL FLOW TRIGGER
-- ============================================================================
if prompt.FlowDir == "Vertical (Spine Down, Layers Left)" or prompt.FlowDir == 0 then
    VerticalLayout(userGapX, userGapY, userTileHeight)
elseif prompt.FlowDir == "Horizontal (Spine Left, Layers Top)" or prompt.FlowDir == 1 then
    HorizontalLayout(userGapX, userGapY, userTileHeight)
else
    print("Unknown layout selection.")
end