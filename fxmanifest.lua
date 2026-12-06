shared_script '@ElectronAC/src/include/shared.lua'
fx_version 'cerulean'
game 'gta5'

author 'Abdullah & Jehad'
description 'سكربت إدارة الفعاليات الاحترافي بنظام NUI المتطور'
version '2.0.0'

ui_page 'html/ui.html'

client_scripts {
    'client.lua'
}

server_scripts {
    'server.lua'
}

files {
    'html/ui.html',
    'html/ui.css',
    'html/ui.js'
}
