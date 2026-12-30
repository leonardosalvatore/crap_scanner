@tool
# Puts the USB plugin into the Android app. Has no part in the Linux viewer.
extends EditorPlugin

var _export := Export.new()


func _enter_tree() -> void:
	add_export_plugin(_export)


func _exit_tree() -> void:
	remove_export_plugin(_export)


class Export extends EditorExportPlugin:
	func _get_name() -> String:
		return "UsbSerial"

	func _supports_platform(platform: EditorExportPlatform) -> bool:
		return platform is EditorExportPlatformAndroid

	func _get_android_libraries(_platform: EditorExportPlatform, _debug: bool) -> PackedStringArray:
		return ["res://addons/usb_serial/usb_serial.aar"]

	func _get_android_dependencies(_platform: EditorExportPlatform, _debug: bool) -> PackedStringArray:
		return ["com.github.mik3y:usb-serial-for-android:3.12.0"]

	func _get_android_dependencies_maven_repos(_platform: EditorExportPlatform, _debug: bool) -> PackedStringArray:
		return ["https://jitpack.io"]
