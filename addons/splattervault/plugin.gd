@tool
extends EditorPlugin
## Registers the [code]SplatterVault[/code] autoload when the plugin is enabled, and removes it when disabled.

const AUTOLOAD_NAME := "SplatterVault"


func _enable_plugin() -> void:
	add_autoload_singleton(AUTOLOAD_NAME, _autoload_path())


func _disable_plugin() -> void:
	remove_autoload_singleton(AUTOLOAD_NAME)


func _autoload_path() -> String:
	var plugin_script: Script = get_script()
	return plugin_script.resource_path.get_base_dir().path_join("splattervault.gd")
