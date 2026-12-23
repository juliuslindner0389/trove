# How the window of Trove.dmg looks, read by dmgbuild.
app = defines["app"]
files = [app]
symlinks = {"Applications": "/Applications"}
icon_locations = {"Trove.app": (160, 175), "Applications": (440, 175)}
background = defines["background"]
window_rect = ((200, 200), (600, 380))
icon_size = 128
text_size = 14
format = "UDZO"
filesystem = "HFS+"
show_status_bar = show_tab_view = show_toolbar = show_pathbar = show_sidebar = False
