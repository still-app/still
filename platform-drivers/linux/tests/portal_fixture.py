#!/usr/bin/python3
import os,sys,json
from gi.repository import Gio,GLib
code=int(sys.argv[1]); report=sys.argv[2]
loop=GLib.MainLoop(); ready=False
xml='''<node><interface name="org.freedesktop.portal.Wallpaper"><property name="version" type="u" access="read"/><method name="SetWallpaperFile"><arg type="s" direction="in"/><arg type="h" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method></interface></node>'''
iface=Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0]
def method(bus,sender,path,interface,name,parameters,invocation):
    parent,index,options=parameters.unpack()
    fd=invocation.get_message().get_unix_fd_list().get(index)
    signature=os.read(fd,8);os.close(fd)
    assert signature==b'\x89PNG\r\n\x1a\n',signature
    handle='/org/freedesktop/portal/desktop/request/audit/check'
    with open(report,'w') as f: json.dump(dict(method=name,fd_png=True,response=code,set_on=options['set-on']),f)
    invocation.return_value(GLib.Variant('(o)',(handle,)))
    def response():
        bus.emit_signal(sender,handle,'org.freedesktop.portal.Request','Response',GLib.Variant('(ua{sv})',(code,{})))
        return False
    GLib.timeout_add(60,response)
def bus_acquired(bus,name):
    bus.register_object('/org/freedesktop/portal/desktop',iface,method,lambda *args: GLib.Variant('u',1),None)
def name_acquired(*args):
    print('READY',flush=True)
Gio.bus_own_name(Gio.BusType.SESSION,'org.freedesktop.portal.Desktop',Gio.BusNameOwnerFlags.NONE,bus_acquired,name_acquired,None)
loop.run()
