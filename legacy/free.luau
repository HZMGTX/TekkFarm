if game:IsLoaded() ~= true then game.Loaded:Wait() end

local function newcloneref(instance)
    if instance == nil then return nil end
    if cloneref ~= nil then
        local ok, cloned = pcall(cloneref, instance)
        if ok and cloned ~= nil then return cloned end
    end
    return instance
end

local s = {
    wp = newcloneref(game:GetService("Workspace")),
    rs = newcloneref(game:GetService("ReplicatedStorage")),
    gui = newcloneref(game:GetService("GuiService")),
    plrs = newcloneref(game:GetService("Players")),
    startergui = newcloneref(game:GetService("StarterGui")),
    vip = newcloneref(game:GetService("VirtualInputManager")),
    uip = newcloneref(game:GetService("UserInputService")),
    http = newcloneref(game:GetService("HttpService")),
}

local a = {
    target = 'Titan',
    nape = nil,
    titan = nil,
    titanroot = nil,
}

s.startergui:SetCore("SendNotification", {
    Title = "Tekkit Hub", 
    Text = "Execution Check."
});


local postrem = nil
local function fire(...)

    local args = {...}

    if postrem ~= nil and typeof(postrem) == "Instance" and postrem:IsA("RemoteEvent") then
        postrem:FireServer(table.unpack(args))
    else
        local ass = s.rs:FindFirstChild("Assets")
        local remotes = ass and ass:FindFirstChild("Remotes")
        local rem = remotes and remotes:FindFirstChild("POST")

        if rem then
            postrem = rem
            rem:FireServer(table.unpack(args))
        end
    end

end

local invokerem = nil
local function invoke(...)
    
    local args = {...}

    if invokerem ~= nil and typeof(invokerem) == "Instance" and invokerem:IsA("RemoteFunction") then
        return invokerem:InvokeServer(table.unpack(args))
    else
        local ass = s.rs:FindFirstChild("Assets")
        local remotes = ass and ass:FindFirstChild("Remotes")
        local rem = remotes and remotes:FindFirstChild("GET")

        if rem then
            invokerem = rem
            return rem:InvokeServer(table.unpack(args))
        end
    end

end

local function presskey(keycode)
    if not s.vip then return end
    s.vip:SendKeyEvent(true, keycode, false, game)
    task.wait(0.1)
    s.vip:SendKeyEvent(false, keycode, false, game)
end

local function click(x, y)
    if s.gui.MenuIsOpen == false then
        if s.uip.TouchEnabled then
            s.vip:SendTouchEvent(x or 1, y or 1, 1, true, false, game)
            s.vip:SendTouchEvent(x or 1, y or 1, 1, false, false, game)
        end
        s.vip:SendMouseButtonEvent(x or 1, y or 1, 0, true, game, 0)
        s.vip:SendMouseButtonEvent(x or 1, y or 1, 0, false, game, 0)
    end
end

local function pressgui(button)
    s.gui.SelectedObject = button

    if s.gui.SelectedObject == button then
        presskey(Enum.KeyCode.Return)
    end
end

local function defineplayer()
    local plr = s.plrs.LocalPlayer
    local char = plr and plr.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    local hum = char and char:FindFirstChildOfClass("Humnaoid")
    local rig = char and char:FindFirstChild("Rig_" .. plr.Name)

    return plr, char, root, hum, rig
end

local lastafkcheck = os.clock()
local function checkafk()
    if os.clock() - lastafkcheck >= 0.5 then
        lastafkcheck = os.clock()

        local plr = defineplayer()
        local plrgui = plr and plr:FindFirstChild("PlayerGui")
        local int = plrgui and plrgui:FindFirstChild("Interface")
        local playing = int and int:FindFirstChild("Playing")
        local yes = playing and playing:FindFirstChild("Yes")
        if playing and yes and playing.Visible then
            pressgui(yes)
        end
    end
end

local function definetitans()
    local titansfolder = s.wp:FindFirstChild("Titans")
    local titans = {}

    if titansfolder then
        for _, titan in pairs(titansfolder:GetChildren()) do
            if titan:IsA("Model") and titan:FindFirstChildOfClass("Humanoid") then
                table.insert(titans, titan)
            end
        end
    end


    return titans
end

local function nearestTitan()
    
    local titans = definetitans()
    local nearest = math.huge

    local _, _, root = defineplayer()

    if root and titans then
        
        for _, titan in pairs(titans) do
            local titanroot = titan:FindFirstChild("HumanoidRootPart")



            if titanroot then
                local dis = (root.Position - titanroot.Position).Magnitude
                if dis < nearest then
                    nearest = dis


                    local hitboxes = titan:FindFirstChild("Hitboxes")
                    local hit = hitboxes and hitboxes:FindFirstChild("Hit")
                    local nape = hit and hit:FindFirstChild("Nape")

                    if nape then
                        a.nape = nape
                    end

                    a.titanroot = titanroot
                    a.titan = titan

                end
            end


        end
    end
end

local laststation
local laststationcheck = 0
local function getstation()
    if os.time() - laststationcheck >= 3 then
        laststationcheck = os.time()
        local tallest = 0
        local _, _, root = defineplayer()
        local returning = nil
        if root then
            for _, desc in pairs(s.wp:GetDescendants()) do
                if desc.Name == "GasTanks" then
                    local refill = desc:FindFirstChild("Refill")
                    if refill then
                        local y = refill.Position.Y
                        if y >= 0 and y >= tallest then
                            tallest = y
                            returning = refill
                        end
                    end
                end
            end
        end
        laststation = returning
        return returning
    else
        return laststation
    end
end

local lastreload = os.clock()
local lasthit = os.clock()
local function hitnormal()
    
    if (os.clock() - lasthit >= 0.9) and (os.clock() - lastreload >= 1) then
        lasthit = os.clock()


        local _, _, root = defineplayer()
        nearestTitan()



        if a.nape and a.titanroot and a.titan and root then 

            local dis = (root.Position - a.titanroot.Position).Magnitude
            if dis <= 150 then
                click(1,1)
                fire("Attacks", "Slash", true)
                task.wait(0.1)
                fire("Hitboxes", "Register", a.nape, (math.random(10, 100) / 100) )
                task.wait(0.1)
                fire("Attacks", "Slash", false)
            end
        end
    end

end

local function noclip()
    local _, char = defineplayer()
    if char then
        for _, part in pairs(char:GetChildren()) do
            if part:IsA("BasePart") then
                part.CanCollide = false
            end
        end
    end
end

local lastfullreloadremote = os.clock()
local lasthover = os.clock()
local function hover()
    
    if os.clock() - lasthover >= 0.1 then
        lasthover = os.clock()
        local plr, char, root = defineplayer()
        nearestTitan()

        if root and a.titanroot and a.titan then
            
            local finalpos = a.titanroot.Position + Vector3.new(0, 100, 0)

            if a.target == "Station" then
                local station = getstation()
                if station then
                    finalpos = station.Position + Vector3.new(0, 10, 0)

                    local dis = (root.Position - finalpos).Magnitude
                    local dir = (finalpos - root.Position).Unit

                    local finalspeed = dis and dir and math.clamp(dis * 10, 0, 900)
                    if finalspeed then
                        root.AssemblyLinearVelocity = dir * finalspeed
                        task.spawn(noclip)

                        if os.clock() - lastfullreloadremote >= 4 then
                            lastfullreloadremote = os.clock()
                            invoke("Attacks", "Reload", station)
                        end

                        return
                    end

                end
            end


                    
                    local toTarget = finalpos - root.Position
                    local flat = Vector3.new(toTarget.X, 0, toTarget.Z)
                    local dist = flat.Magnitude
                    local vertical = Vector3.new(0, (finalpos.Y - root.Position.Y) * 6, 0)
                    local vel

                    if dist > 0.01 then
                        local radial = flat / dist
                        local tangent = Vector3.new(-radial.Z, 0, radial.X)
                        vel = tangent * 650 + radial * ((dist - 45) * 6) + vertical
                    else
                        vel = vertical
                    end

                    if vel.X ~= vel.X or vel.Y ~= vel.Y or vel.Z ~= vel.Z then
                        vel = vertical
                    end

                    local cap = 900
                    if vel.Magnitude > cap then
                        vel = (cap > 0) and (vel.Unit * cap) or Vector3.zero
                    end
                    root.AssemblyLinearVelocity = vel
                    task.spawn(noclip)
        end
    end
end

local lastretrycheck = os.clock()
local function checkretry()
    
    if os.clock() - lastretrycheck >= 2 then
        lastretrycheck = os.clock()


        local plr = defineplayer()
        local plrgui = plr and plr:FindFirstChild("PlayerGui")
        local int = plrgui and plrgui:FindFirstChild("Interface")
        local rewards = int and int:FindFirstChild("Rewards")
        if rewards and rewards.Visible == true then

            local main = rewards:FindFirstChild("Main")
            local info = main and main:FindFirstChild("Info")
            local main2 = info and info:FindFirstChild("Main")
            local buttons = main2 and main2:FindFirstChild("Buttons")

            local retry = buttons and buttons:FindFirstChild("Retry")
            local retrytext = retry and retry:FindFirstChild("Title")

            if retry and retrytext and not string.find(string.lower(retrytext.Text), "starting") then
                pressgui(retry)
            end
            
        end

    end

end

local function reload()
    
    if (os.clock() - lastreload >= 2) and (os.clock() - lastfullreloadremote >= 6) then
        lastreload = os.clock()

        invoke("Blades", "Reload")

    end

end

local lastfullreload = os.clock()
local function fullreload()
    
    if os.clock() - lastfullreload >= 2 then
        lastreload = os.clock()

        a.target = "Station"

    end

end

local lastreloadcheck = os.clock()
local function checkreload()
    
    if os.clock() - lastreloadcheck >= 0.5 then
        lastreloadcheck = os.clock()

        local _, _, _, _, rig = defineplayer()
        local lefthand = rig and rig:FindFirstChild("LeftHand")
        local blade = lefthand and lefthand:FindFirstChild("Blade_1")

        if blade then
            
            if blade.Transparency == 1 then

                local sets = 3
                local torso
                for _, chi in pairs(rig:GetChildren()) do
                    if chi:FindFirstChild("Left_3") then torso = chi; break end
                end

                if torso and torso:FindFirstChild("Left_3") and torso:FindFirstChild("Left_3"):GetAttribute("Used") then sets = 0 end

                if sets == 0 then
                    fullreload()
                    return
                else
                    reload()
                end
            end

        end
        



        a.target = "Titan"
    end
end




task.spawn(function()
    while true do
    
        task.spawn(hover)
        task.spawn(hitnormal)
        task.spawn(checkretry)
        task.spawn(checkreload)
        task.spawn(checkafk)

        task.wait(0.1)
    end
end)






