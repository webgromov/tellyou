# The look of the installer window, for dmgbuild:
#   dmgbuild -s tools/dmg-settings.py -D app=build/tellyou.app tellyou build/tellyou.dmg
import os.path

app = defines.get("app", "build/tellyou.app")
name = os.path.basename(app)

format = "UDZO"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = "assets/AppIcon.icns"

# The picture has a twice-as-sharp twin beside it, background@2x.png: both go in.
background = "assets/dmg/background.png"
window_rect = ((200, 140), (660, 428))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

arrange_by = None
icon_size = 128
text_size = 13
icon_locations = {name: (180, 165), "Applications": (480, 165)}
