package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"

	cp "github.com/otiai10/copy"
	"gopkg.in/yaml.v3"
)

type manifest struct {
	Version int          `json:"version"`
	Server  serverSchema `json:"server"`
	Files   []fileSchema `json:"files"`
}

type serverSchema struct {
	Family      string `json:"family"`
	DisplayName string `json:"displayName"`
	AppVersion  string `json:"appVersion,omitempty"`
}

type fileSchema struct {
	Path            string          `json:"path"`
	Format          string          `json:"format"`
	Label           string          `json:"label"`
	Description     string          `json:"description,omitempty"`
	Documentation   string          `json:"documentation,omitempty"`
	Sections        []sectionSchema `json:"sections"`
	CreateIfMissing bool            `json:"-"`
}

type sectionSchema struct {
	ID          string        `json:"id"`
	Label       string        `json:"label"`
	Description string        `json:"description,omitempty"`
	Fields      []fieldSchema `json:"fields"`
}

type fieldSchema struct {
	Key             string   `json:"key"`
	Label           string   `json:"label"`
	Description     string   `json:"description"`
	Documentation   string   `json:"documentation"`
	Type            string   `json:"type"`
	Values          []string `json:"values,omitempty"`
	Min             *float64 `json:"min,omitempty"`
	Max             *float64 `json:"max,omitempty"`
	Sensitive       bool     `json:"sensitive,omitempty"`
	RestartRequired bool     `json:"restartRequired,omitempty"`
}

func number(value float64) *float64 { return &value }

func field(key, label, kind, description string) fieldSchema {
	return fieldSchema{
		Key: key, Label: label, Type: kind, Description: description,
		Documentation: "https://minecraft.wiki/w/Server.properties", RestartRequired: true,
	}
}

func documentedField(key, label, kind, description, documentation string) fieldSchema {
	result := field(key, label, kind, description)
	result.Documentation = documentation
	return result
}

func arkManifest(version string) manifest {
	const docs = "https://ark.wiki.gg/wiki/Server_configuration"
	server := []fieldSchema{
		documentedField("ServerSettings.ShowMapPlayerLocation", "Show players on map", "boolean", "Show each player's position on their map.", docs),
		documentedField("ServerSettings.AllowThirdPersonPlayer", "Allow third person", "boolean", "Allow players to use the third-person camera.", docs),
		documentedField("ServerSettings.ServerCrosshair", "Server crosshair", "boolean", "Enable the server-side crosshair option.", docs),
		documentedField("ServerSettings.ServerPassword", "Join password", "secret", "Password required to join; leave empty for a public server.", docs),
		documentedField("ServerSettings.ServerAdminPassword", "Admin password", "secret", "Password used for in-game administrator access.", docs),
		documentedField("ServerSettings.RCONEnabled", "Enable RCON", "boolean", "Enable remote console administration.", docs),
		documentedField("ServerSettings.KickIdlePlayersPeriod", "Idle kick seconds", "number", "Seconds before an idle player is removed.", docs),
		documentedField("ServerSettings.AutoSavePeriodMinutes", "Autosave interval", "number", "Minutes between automatic saves.", docs),
		documentedField("ServerSettings.MaxTamedDinos", "Maximum tamed dinos", "integer", "Global tamed dinosaur limit.", docs),
		documentedField("ServerSettings.ItemStackSizeMultiplier", "Item stack multiplier", "number", "Multiplier applied to normal item stack sizes.", docs),
	}
	server[3].Sensitive, server[4].Sensitive = true, true
	server[6].Min, server[7].Min, server[8].Min, server[9].Min = number(0), number(0), number(0), number(0)

	transfers := []fieldSchema{}
	for _, item := range []struct{ key, label, description string }{
		{"noTributeDownloads", "Disable tribute downloads", "Disable all CrossARK tribute downloads."},
		{"PreventDownloadDinos", "Prevent dino downloads", "Prevent downloading uploaded creatures."},
		{"PreventDownloadItems", "Prevent item downloads", "Prevent downloading uploaded items."},
		{"PreventDownloadSurvivors", "Prevent survivor downloads", "Prevent downloading uploaded survivors."},
		{"PreventUploadDinos", "Prevent dino uploads", "Prevent uploading creatures."},
		{"PreventUploadItems", "Prevent item uploads", "Prevent uploading items."},
		{"PreventUploadSurvivors", "Prevent survivor uploads", "Prevent uploading survivors."},
	} {
		transfers = append(transfers, documentedField("ServerSettings."+item.key, item.label, "boolean", item.description, docs))
	}

	gameplay := []fieldSchema{
		documentedField("/script/shootergame.shootergamemode.DifficultyOffset", "Difficulty offset", "number", "Base world difficulty offset.", docs),
		documentedField("/script/shootergame.shootergamemode.OverrideOfficialDifficulty", "Official difficulty override", "number", "Override the maximum wild creature difficulty.", docs),
		documentedField("/script/shootergame.shootergamemode.XPMultiplier", "XP multiplier", "number", "Multiplier for experience gains.", docs),
		documentedField("/script/shootergame.shootergamemode.TamingSpeedMultiplier", "Taming speed", "number", "Multiplier for taming progress.", docs),
		documentedField("/script/shootergame.shootergamemode.HarvestAmountMultiplier", "Harvest amount", "number", "Multiplier for harvested resource amounts.", docs),
		documentedField("/script/shootergame.shootergamemode.HarvestHealthMultiplier", "Harvest health", "number", "Multiplier for resource-node health.", docs),
		documentedField("/script/shootergame.shootergamemode.MatingIntervalMultiplier", "Mating interval", "number", "Multiplier for the delay between mating attempts.", docs),
		documentedField("/script/shootergame.shootergamemode.EggHatchSpeedMultiplier", "Egg hatch speed", "number", "Multiplier for egg incubation speed.", docs),
		documentedField("/script/shootergame.shootergamemode.BabyMatureSpeedMultiplier", "Baby maturation speed", "number", "Multiplier for baby creature maturation.", docs),
		documentedField("/script/shootergame.shootergamemode.ResourcesRespawnPeriodMultiplier", "Resource respawn period", "number", "Multiplier for resource respawn time.", docs),
		documentedField("/script/shootergame.shootergamemode.bAllowUnlimitedRespecs", "Unlimited respecs", "boolean", "Allow repeated Mindwipe respecs.", docs),
		documentedField("/script/shootergame.shootergamemode.bUseSingleplayerSettings", "Single-player scaling", "boolean", "Apply the additional single-player balancing multipliers.", docs),
	}
	for index := 0; index < 10; index++ {
		gameplay[index].Min = number(0)
	}

	return manifest{Version: 1, Server: serverSchema{Family: "ark", DisplayName: "ARK: Survival Evolved", AppVersion: version}, Files: []fileSchema{
		{
			Path: "serverfiles/ShooterGame/Saved/Config/LinuxServer/GameUserSettings.ini", Format: "unreal-ini", Label: "GameUserSettings.ini",
			Description: "ARK server access, administration, and transfer settings. Every additional option remains editable in Raw mode.", Documentation: docs,
			Sections: []sectionSchema{
				{ID: "server", Label: "Server and administration", Fields: server},
				{ID: "transfers", Label: "CrossARK transfers", Fields: transfers},
				{ID: "session", Label: "Session", Fields: []fieldSchema{
					documentedField("SessionSettings.SessionName", "Session name", "string", "Name advertised in the ARK and Steam server browsers.", docs),
					documentedField("/Script/Engine.GameSession.MaxPlayers", "Maximum players", "integer", "Maximum simultaneous players.", docs),
				}},
			},
		},
		{
			Path: "serverfiles/ShooterGame/Saved/Config/LinuxServer/Game.ini", Format: "unreal-ini", Label: "Game.ini",
			Description: "ARK progression, breeding, harvesting, and balance settings. Advanced arrays and overrides remain editable in Raw mode.", Documentation: docs,
			Sections: []sectionSchema{{ID: "gameplay", Label: "World and progression", Fields: gameplay}},
		},
	}}
}

func minecraftManifest(version string) manifest {
	general := []fieldSchema{
		field("motd", "Message of the day", "string", "Text shown in the multiplayer server list."),
		field("server-ip", "Bind address", "string", "Address the server binds to; leave empty for all interfaces."),
		field("server-port", "Server port", "integer", "TCP game port."),
		field("max-players", "Maximum players", "integer", "Maximum simultaneous players."),
		field("online-mode", "Online mode", "boolean", "Verify players with Minecraft account services."),
		field("prevent-proxy-connections", "Prevent proxy connections", "boolean", "Reject connections whose ISP or ASN differs from authentication data."),
		field("white-list", "Allowlist", "boolean", "Only allow players in the allowlist."),
		field("enforce-whitelist", "Enforce allowlist", "boolean", "Remove non-allowlisted online players when the allowlist reloads."),
		field("enable-status", "Server-list status", "boolean", "Answer server-list status requests."),
		field("hide-online-players", "Hide online players", "boolean", "Hide the player sample in status replies."),
	}
	general[2].Min, general[2].Max = number(1), number(65535)
	general[3].Min, general[3].Max = number(1), number(100000)

	world := []fieldSchema{
		field("level-name", "World name", "string", "World directory name."),
		field("level-seed", "World seed", "string", "Seed used when generating a new world."),
		field("level-type", "World type", "string", "World-generation preset or type."),
		field("generator-settings", "Generator settings", "string", "JSON world-generator settings."),
		field("generate-structures", "Generate structures", "boolean", "Generate villages and other structures."),
		field("difficulty", "Difficulty", "enum", "Default world difficulty."),
		field("gamemode", "Game mode", "enum", "Default game mode."),
		field("force-gamemode", "Force game mode", "boolean", "Force the default game mode when players join."),
		field("hardcore", "Hardcore", "boolean", "Enable hardcore mode."),
		field("pvp", "Player versus player", "boolean", "Allow players to damage each other."),
		field("allow-nether", "Allow Nether", "boolean", "Allow travel to the Nether."),
		field("allow-flight", "Allow flight", "boolean", "Do not kick players detected as flying."),
		field("spawn-animals", "Spawn animals", "boolean", "Enable passive animal spawning."),
		field("spawn-monsters", "Spawn monsters", "boolean", "Enable hostile mob spawning."),
		field("spawn-npcs", "Spawn NPCs", "boolean", "Enable villager spawning."),
		field("spawn-protection", "Spawn protection", "integer", "Protected radius around world spawn."),
		field("max-world-size", "Maximum world size", "integer", "Maximum world border radius."),
	}
	world[5].Values = []string{"peaceful", "easy", "normal", "hard"}
	world[6].Values = []string{"survival", "creative", "adventure", "spectator"}
	world[15].Min, world[15].Max = number(0), number(29999984)
	world[16].Min, world[16].Max = number(1), number(29999984)

	performance := []fieldSchema{
		field("view-distance", "View distance", "integer", "Server-side chunk view distance."),
		field("simulation-distance", "Simulation distance", "integer", "Chunk distance in which entities and ticks are simulated."),
		field("max-tick-time", "Maximum tick time", "integer", "Watchdog threshold in milliseconds; -1 disables it."),
		field("network-compression-threshold", "Compression threshold", "integer", "Packet size at which network compression begins."),
		field("entity-broadcast-range-percentage", "Entity broadcast range", "integer", "Percentage multiplier for entity broadcast distance."),
		field("player-idle-timeout", "Idle timeout", "integer", "Minutes before an idle player is kicked; 0 disables it."),
		field("rate-limit", "Packet rate limit", "integer", "Maximum packets per second before a client is kicked; 0 disables it."),
		field("sync-chunk-writes", "Synchronous chunk writes", "boolean", "Write chunk data synchronously."),
		field("use-native-transport", "Native transport", "boolean", "Use Linux native packet transport when available."),
	}
	performance[0].Min, performance[0].Max = number(2), number(32)
	performance[1].Min, performance[1].Max = number(2), number(32)
	performance[3].Min = number(-1)
	performance[4].Min, performance[4].Max = number(10), number(1000)
	performance[5].Min, performance[6].Min = number(0), number(0)

	admin := []fieldSchema{
		field("enable-rcon", "Enable RCON", "boolean", "Enable remote console access."),
		field("rcon.port", "RCON port", "integer", "Remote console TCP port."),
		field("rcon.password", "RCON password", "secret", "Remote console password."),
		field("broadcast-rcon-to-ops", "Broadcast RCON to operators", "boolean", "Show RCON command output to operators."),
		field("enable-query", "Enable query", "boolean", "Enable the GameSpy4 query protocol."),
		field("query.port", "Query port", "integer", "GameSpy4 query UDP port."),
		field("enable-command-block", "Command blocks", "boolean", "Enable command blocks."),
		field("broadcast-console-to-ops", "Broadcast console to operators", "boolean", "Show console command output to operators."),
		field("function-permission-level", "Function permission level", "integer", "Permission level used by functions."),
		field("op-permission-level", "Operator permission level", "integer", "Default permission level for operators."),
	}
	admin[1].Min, admin[1].Max = number(1), number(65535)
	admin[2].Sensitive = true
	admin[5].Min, admin[5].Max = number(1), number(65535)
	admin[8].Min, admin[8].Max = number(1), number(4)
	admin[9].Min, admin[9].Max = number(1), number(4)

	return manifest{Version: 1, Server: serverSchema{Family: "minecraft", DisplayName: "Minecraft Server", AppVersion: version}, Files: []fileSchema{{
		Path: "server.properties", Format: "java-properties", Label: "server.properties",
		Description:   "Minecraft dedicated-server settings. Version-specific and unknown keys remain editable in Raw mode.",
		Documentation: "https://minecraft.wiki/w/Server.properties",
		Sections: []sectionSchema{
			{ID: "general", Label: "Server access", Fields: general},
			{ID: "world", Label: "World and gameplay", Fields: world},
			{ID: "performance", Label: "Performance and networking", Fields: performance},
			{ID: "administration", Label: "Administration", Fields: admin},
		},
	}}}
}

func rawFile(path, label, format, description, documentation string) fileSchema {
	return fileSchema{Path: path, Label: label, Format: format, Description: description, Documentation: documentation, Sections: []sectionSchema{}}
}

func managedFile(path, label, format, description, documentation string) fileSchema {
	file := rawFile(path, label, format, description, documentation)
	file.CreateIfMissing = true
	return file
}

func familyManifest(source string, appVersion string) (manifest, error) {
	source = filepath.ToSlash(source)
	if strings.Contains(source, "/minecraft/") {
		if strings.Contains(source, "/cuberite/") {
			const docs = "https://book.cuberite.org/"
			return manifest{1, serverSchema{"minecraft-cuberite", "Cuberite Server", appVersion}, []fileSchema{
				managedFile("settings.ini", "settings.ini", "ini", "Cuberite server-wide settings.", docs),
				rawFile("webadmin.ini", "webadmin.ini", "ini", "Cuberite WebAdmin settings.", docs),
				rawFile("world/world.ini", "world/world.ini", "ini", "Cuberite overworld settings.", docs),
				rawFile("world_nether/world.ini", "world_nether/world.ini", "ini", "Cuberite Nether world settings.", docs),
				rawFile("world_the_end/world.ini", "world_the_end/world.ini", "ini", "Cuberite End world settings.", docs),
				rawFile("monsters.ini", "monsters.ini", "ini", "Cuberite monster behaviour settings.", docs),
				rawFile("motd.txt", "motd.txt", "raw", "Cuberite message of the day.", docs),
				rawFile("crafting.txt", "crafting.txt", "raw", "Cuberite crafting recipes.", docs),
				rawFile("brewing.txt", "brewing.txt", "raw", "Cuberite brewing recipes.", docs),
				rawFile("furnace.txt", "furnace.txt", "raw", "Cuberite furnace recipes.", docs),
				rawFile("items.ini", "items.ini", "ini", "Cuberite item identifiers.", docs),
			}}, nil
		}
		return minecraftManifest(appVersion), nil
	}

	type family struct {
		name, docs string
		files      []fileSchema
	}
	const lgsmDocs = "https://docs.linuxgsm.com/configuration/linuxgsm-config"
	families := map[string]family{
		"arkserver": {"ARK: Survival Evolved", "https://ark.wiki.gg/wiki/Server_configuration", nil},
		"cs2server": {"Counter-Strike 2", "https://docs.linuxgsm.com/configuration/game-server-config", []fileSchema{
			managedFile("lgsm/config-lgsm/cs2server/cs2server.cfg", "cs2server.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs),
			rawFile("serverfiles/game/csgo/cfg/server.cfg", "server.cfg", "key-value", "Counter-Strike 2 game-server configuration.", "https://developer.valvesoftware.com/wiki/Counter-Strike_2/Dedicated_Servers"),
		}},
		"csgoserver": {"Counter-Strike: Global Offensive", "https://docs.linuxgsm.com/configuration/game-server-config", []fileSchema{
			managedFile("lgsm/config-lgsm/csgoserver/csgoserver.cfg", "csgoserver.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs),
			rawFile("serverfiles/csgo/cfg/csgoserver.cfg", "csgoserver.cfg", "key-value", "Counter-Strike: Global Offensive game-server configuration.", "https://developer.valvesoftware.com/wiki/Counter-Strike:_Global_Offensive/Dedicated_Servers"),
		}},
		"dayzserver": {"DayZ", "https://community.bistudio.com/wiki/DayZ:Server_Configuration", []fileSchema{
			managedFile("lgsm/config-lgsm/dayzserver/common.cfg", "common.cfg", "key-value", "LinuxGSM settings shared by DayZ instances.", lgsmDocs),
			managedFile("lgsm/config-lgsm/dayzserver/dayzserver.cfg", "dayzserver.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs),
			rawFile("serverfiles/cfg/dayzserver.server.cfg", "dayzserver.server.cfg", "key-value", "DayZ game-server configuration.", "https://community.bistudio.com/wiki/DayZ:Server_Configuration"),
		}},
		"gmodserver": {"Garry's Mod", "https://docs.linuxgsm.com/configuration/game-server-config", []fileSchema{
			managedFile("lgsm/config-lgsm/gmodserver/gmodserver.cfg", "gmodserver.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs),
			rawFile("serverfiles/garrysmod/cfg/gmodserver.cfg", "gmodserver.cfg", "key-value", "Garry's Mod game-server configuration.", "https://wiki.facepunch.com/gmod/Downloading_a_Dedicated_Server"),
		}},
		"pwserver": {"Palworld", "https://tech.palworldgame.com/settings-and-operation/configuration/", []fileSchema{
			managedFile("lgsm/config-lgsm/pwserver/common.cfg", "common.cfg", "key-value", "LinuxGSM settings shared by Palworld instances.", lgsmDocs),
			managedFile("lgsm/config-lgsm/pwserver/pwserver.cfg", "pwserver.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs),
			rawFile("serverfiles/Pal/Saved/Config/LinuxServer/PalWorldSettings.ini", "PalWorldSettings.ini", "unreal-ini", "Palworld game-server configuration.", "https://tech.palworldgame.com/settings-and-operation/configuration/"),
		}},
		"pzserver": {"Project Zomboid", "https://pzwiki.net/wiki/Server_settings", []fileSchema{
			managedFile("lgsm/config-lgsm/pzserver/pzserver.cfg", "pzserver.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs),
			rawFile("Zomboid/Server/pzserver.ini", "pzserver.ini", "ini", "Project Zomboid game-server configuration.", "https://pzwiki.net/wiki/Server_settings"),
		}},
		"sdtdserver": {"7 Days to Die", "https://developer.valvesoftware.com/wiki/7_Days_to_Die_Dedicated_Server", []fileSchema{
			managedFile("lgsm/config-lgsm/sdtdserver/sdtdserver.cfg", "sdtdserver.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs),
			rawFile("serverfiles/sdtdserver.xml", "sdtdserver.xml", "xml-properties", "7 Days to Die game-server configuration.", "https://developer.valvesoftware.com/wiki/7_Days_to_Die_Dedicated_Server"),
		}},
		"untserver": {"Unturned", "https://docs.smartlydressedgames.com/en/stable/servers/server-hosting.html", []fileSchema{
			managedFile("lgsm/config-lgsm/untserver/untserver.cfg", "untserver.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs),
			rawFile("serverfiles/Servers/untserver/Config.json", "Config.json", "json", "Unturned game-server configuration.", "https://docs.smartlydressedgames.com/en/stable/servers/server-hosting.html"),
			rawFile("serverfiles/Servers/untserver/Commands.dat", "Commands.dat", "key-value", "Unturned startup commands and server identity.", "https://docs.smartlydressedgames.com/en/stable/servers/server-hosting.html"),
			rawFile("serverfiles/Servers/untserver/WorkshopDownloadConfig.json", "WorkshopDownloadConfig.json", "json", "Unturned workshop download configuration.", "https://docs.smartlydressedgames.com/en/stable/servers/server-hosting.html"),
		}},
	}
	for id, spec := range families {
		if strings.Contains(source, "/lgsm/"+id) {
			if id == "arkserver" {
				ark := arkManifest(appVersion)
				ark.Files = append([]fileSchema{managedFile("lgsm/config-lgsm/arkserver/arkserver.cfg", "arkserver.cfg", "key-value", "LinuxGSM instance overrides.", lgsmDocs)}, ark.Files...)
				return ark, nil
			}
			return manifest{1, serverSchema{"lgsm-" + id, spec.name, appVersion}, spec.files}, nil
		}
	}
	if strings.Contains(source, "/rust/rust-") {
		return manifest{1, serverSchema{"rust", "Rust Server", appVersion}, []fileSchema{
			managedFile("server/druid/cfg/server.cfg", "server.cfg", "key-value", "Rust server convars. Every convar remains editable in Raw mode.", "https://wiki.facepunch.com/rust/Creating-a-server"),
		}}, nil
	}
	if strings.Contains(source, "/hytale/") {
		return manifest{1, serverSchema{"hytale", "Hytale Server", appVersion}, []fileSchema{
			rawFile("Server/config.json", "config.json", "json", "Hytale server configuration.", "https://support.hytale.com/hc/en-us/articles/45326769420827-Hytale-Server-Manual"),
			rawFile("Server/permissions.json", "permissions.json", "json", "Hytale permissions configuration.", "https://support.hytale.com/hc/en-us/articles/45326769420827-Hytale-Server-Manual"),
			rawFile("Server/whitelist.json", "whitelist.json", "json", "Hytale player allowlist.", "https://support.hytale.com/hc/en-us/articles/45326769420827-Hytale-Server-Manual"),
			rawFile("Server/bans.json", "bans.json", "json", "Hytale player ban list.", "https://support.hytale.com/hc/en-us/articles/45326769420827-Hytale-Server-Manual"),
		}}, nil
	}
	return manifest{}, fmt.Errorf("no configuration UI catalog entry for %s", source)
}

// stageAuthored preserves authored projects and artifacts, not local build caches.
func stageAuthored(source, destination string) error {
	if _, err := os.Stat(filepath.Join(source, "scroll.yaml")); err != nil {
		return fmt.Errorf("source scroll.yaml: %w", err)
	}
	return cp.Copy(source, destination, cp.Options{Skip: func(_ os.FileInfo, src, _ string) (bool, error) {
		switch filepath.Base(src) {
		case "target", ".git", "node_modules", "__pycache__", ".DS_Store":
			return true, nil
		}
		return false, nil
	}})
}

func copyReleaseFiles(source, destination string) error {
	return cp.Copy(source, destination, cp.Options{Skip: func(info os.FileInfo, _, _ string) (bool, error) {
		return info.Name() == ".DS_Store", nil
	}})
}

func stage(source, destination, bundle string) error {
	if source == "" || destination == "" || bundle == "" {
		return errors.New("source, destination, and bundle are required")
	}
	if _, err := os.Stat(filepath.Join(source, "scroll.yaml")); err != nil {
		return fmt.Errorf("source scroll.yaml: %w", err)
	}
	if err := copyReleaseFiles(source, destination); err != nil {
		return fmt.Errorf("copy Scroll: %w", err)
	}
	// Version directories inherit family presentation. Keep it inside the staged
	// release so the lifecycle never depends on mutable category tags afterward.
	if _, err := os.Stat(filepath.Join(destination, ".meta")); os.IsNotExist(err) {
		for parent := filepath.Dir(source); parent != "." && parent != filepath.Dir(parent); parent = filepath.Dir(parent) {
			metadata := filepath.Join(parent, ".meta")
			if info, err := os.Stat(metadata); err == nil && info.IsDir() {
				if err := copyReleaseFiles(metadata, filepath.Join(destination, ".meta")); err != nil {
					return fmt.Errorf("copy presentation: %w", err)
				}
				break
			}
			if filepath.Base(parent) == "scrolls" {
				break
			}
		}
	}

	scrollPath := filepath.Join(destination, "scroll.yaml")
	scrollBytes, err := os.ReadFile(scrollPath)
	if err != nil {
		return err
	}
	var scroll map[string]any
	if err := yaml.Unmarshal(scrollBytes, &scroll); err != nil {
		return fmt.Errorf("parse scroll.yaml: %w", err)
	}
	appVersion, _ := scroll["app_version"].(string)
	configManifest, err := familyManifest(filepath.ToSlash(source), appVersion)
	if err != nil {
		return err
	}
	runtimeManifest := runtimeConfigManifest(configManifest)
	ui, _ := scroll["ui"].(map[string]any)
	if ui == nil {
		ui = map[string]any{}
	}
	uiSource := filepath.Dir(filepath.Dir(bundle))
	commands, _ := scroll["commands"].(map[string]any)
	if commands == nil {
		commands = map[string]any{}
		scroll["commands"] = commands
	}
	ui["private"] = declareUIBuild(commands, "private", uiSource)
	defaultPublic := strings.Contains(filepath.ToSlash(source), "/minecraft/") && ui["public"] == nil
	if defaultPublic {
		ui["public"] = declareUIBuild(commands, "public", filepath.Join(uiSource, "public"))
	}
	scroll["ui"] = ui
	if ui["public"] != nil {
		if err := ensureChunk(scroll, "public-ui", "public"); err != nil {
			return err
		}
	}
	if err := ensureChunk(scroll, "config-admin-ui", "private"); err != nil {
		return err
	}
	for index, file := range configManifest.Files {
		rootPath := strings.Split(filepath.ToSlash(file.Path), "/")[0]
		if err := ensureChunk(scroll, fmt.Sprintf("config-file-%d", index+1), rootPath); err != nil {
			return err
		}
	}
	updatedYAML, err := yaml.Marshal(scroll)
	if err != nil {
		return err
	}
	if err := os.WriteFile(scrollPath, updatedYAML, 0644); err != nil {
		return err
	}

	privateDir := filepath.Join(destination, "private")
	if err := stageUIProject(uiSource, privateDir, bundle); err != nil {
		return err
	}
	if defaultPublic {
		publicDir := filepath.Join(destination, "public")
		publicSource := filepath.Join(uiSource, "public")
		if err := stageUIProject(publicSource, publicDir, filepath.Join(publicSource, "dist", "app.wasm")); err != nil {
			return fmt.Errorf("stage default public UI: %w", err)
		}
		for _, shared := range []string{"build.sh", "wit"} {
			if err := copyReleaseFiles(filepath.Join(uiSource, shared), filepath.Join(publicDir, shared)); err != nil {
				return fmt.Errorf("copy public UI build support: %w", err)
			}
		}
	}
	manifestBytes, err := json.MarshalIndent(runtimeManifest, "", "  ")
	if err != nil {
		return err
	}
	manifestBytes = append(manifestBytes, '\n')
	manifestDir := filepath.Join(destination, "data", ".druid")
	if err := os.MkdirAll(manifestDir, 0755); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(manifestDir, "config-editor.manifest.json"), manifestBytes, 0644); err != nil {
		return err
	}
	return ensureConfigFiles(destination, configManifest)
}

func declareUIBuild(commands map[string]any, scope, source string) map[string]any {
	name := "build_ui_" + scope
	image := "node:24-bookworm-slim"
	recipe := "npm ci --include=optional && npm run build"
	if _, err := os.Stat(filepath.Join(source, "guest", "Cargo.toml")); err == nil {
		image = "rust:1.99-slim-bookworm"
		recipe = "rustup target add wasm32-unknown-unknown && (command -v wasm-tools >/dev/null || cargo install --locked wasm-tools --version 1.262.0) && sh ./build.sh guest/Cargo.toml dist --document=src/view.openui"
	}
	commands[name] = map[string]any{"procedures": []any{map[string]any{
		"image": image, "working_dir": "/app/resources/deployment/" + scope,
		"mounts":  []any{map[string]any{"path": "/app/resources/deployment", "sub_path": "."}},
		"command": []string{"sh", "-ec", recipe},
	}}}
	return map[string]any{"buildcommand": name, "wasm": scope + "/dist/app.wasm"}
}

func stageUIProject(uiSource, destination, bundle string) error {
	if err := cp.Copy(uiSource, destination, cp.Options{Skip: func(_ os.FileInfo, src, _ string) (bool, error) {
		relative, err := filepath.Rel(uiSource, src)
		if err != nil {
			return false, err
		}
		topLevel := strings.Split(filepath.ToSlash(relative), "/")[0]
		path := filepath.ToSlash(relative)
		return filepath.Base(src) == ".DS_Store" || topLevel == "dist" || topLevel == "node_modules" || topLevel == "public" || path == "guest/target" || strings.HasPrefix(path, "guest/target/"), nil
	}}); err != nil {
		return fmt.Errorf("copy UI source: %w", err)
	}
	if err := os.MkdirAll(filepath.Join(destination, "dist"), 0755); err != nil {
		return err
	}
	return copyFile(bundle, filepath.Join(destination, "dist", "app.wasm"))
}

func ensureChunk(scroll map[string]any, name string, path string) error {
	rawChunks, exists := scroll["chunks"]
	if !exists {
		return nil
	}
	chunks, ok := rawChunks.([]any)
	if !ok {
		return fmt.Errorf("scroll chunks must be a list, got %T", rawChunks)
	}
	if len(chunks) == 0 {
		return nil
	}
	for _, value := range chunks {
		chunk, ok := value.(map[string]any)
		if ok {
			chunkPath, _ := chunk["path"].(string)
			if chunkPath == "." || chunkPath == path {
				return nil
			}
		}
	}
	scroll["chunks"] = append(chunks, map[string]any{"name": name, "path": path})
	return nil
}

func runtimeConfigManifest(source manifest) manifest {
	result := source
	result.Files = append([]fileSchema(nil), source.Files...)
	for index := range result.Files {
		result.Files[index].Path = strings.TrimPrefix(result.Files[index].Path, "data/")
	}
	return result
}

func ensureConfigFiles(destination string, configManifest manifest) error {
	for _, file := range configManifest.Files {
		target := filepath.Join(destination, "data", filepath.FromSlash(file.Path))
		if _, err := os.Stat(target); err == nil {
			continue
		} else if !os.IsNotExist(err) {
			return err
		}
		if _, err := os.Stat(target + ".scroll_template"); err == nil {
			continue
		} else if !os.IsNotExist(err) {
			return err
		}
		if _, err := os.Stat(target + ".default"); err == nil {
			continue
		} else if !os.IsNotExist(err) {
			return err
		}
		content := "\n"
		if file.Format == "json" {
			content = "{}\n"
		}
		if strings.Contains(filepath.ToSlash(target), "/server/druid/cfg/server.cfg") {
			content = "// Every Rust server convar is supported here.\nserver.hostname Druid Rust Server\nserver.description A server hosted on druid.gg\nserver.maxplayers 75\nserver.level Procedural Map\nserver.worldsize 1000\nserver.saveinterval 300\nserver.globalchat true\nserver.headerimage https://druid.gg/\nserver.url https://druid.gg/\n"
		}
		if strings.HasSuffix(filepath.ToSlash(target), "/data/settings.ini") {
			content = "[Server]\nDescription=Druid Cuberite Server\nPorts=25565\nMaxPlayers=100\n\n[Worlds]\nDefaultWorld=world\n"
		}
		if !file.CreateIfMissing {
			target += ".default"
		}
		if err := os.MkdirAll(filepath.Dir(target), 0755); err != nil {
			return err
		}
		if err := os.WriteFile(target, []byte(content), 0644); err != nil {
			return err
		}
	}
	return nil
}

func copyFile(source, destination string) error {
	in, err := os.Open(source)
	if err != nil {
		return fmt.Errorf("open UI bundle: %w", err)
	}
	defer in.Close()
	out, err := os.Create(destination)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

func main() {
	if len(os.Args) != 4 {
		fmt.Fprintln(os.Stderr, "usage: go run ./scripts/stage-scroll-ui <source-scroll> <destination> <app.wasm> | --preserve-ui <source-scroll> <destination>")
		os.Exit(2)
	}
	var err error
	if os.Args[1] == "--preserve-ui" {
		err = stageAuthored(os.Args[2], os.Args[3])
	} else {
		err = stage(os.Args[1], os.Args[2], os.Args[3])
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
