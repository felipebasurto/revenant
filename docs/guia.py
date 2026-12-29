"""Generate the Spanish A4 booklet on macOS with uv run --with reportlab docs/guia.py."""
from pathlib import Path
from reportlab.pdfgen import canvas
from reportlab.lib.colors import HexColor
from reportlab.lib.pagesizes import A4
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import Paragraph
from reportlab.lib.styles import ParagraphStyle

root = Path(__file__).parent
for face, fn in [('A','Arial'),('B','Arial Bold')]:
    pdfmetrics.registerFont(TTFont(face, '/System/Library/Fonts/Supplemental/'+fn+'.ttf'))
pdfmetrics.registerFontFamily('A', normal='A', bold='B')
W,H = A4
c = canvas.Canvas(str(root/'Guia-Revenant.pdf'), pagesize=A4, invariant=True)
c.setTitle('Revenant 1.3 • Tu iMac como segunda pantalla')
c.setAuthor('Revenant')
ink, muted, purple, green = '#18172A','#46465E','#5739BA','#00675B'
lilac, mint, pale = '#F0ECFF','#DDF7F0','#F4F5F9'
urls = 'https://github.com/felipebasurto/revenant/releases'
def fill(color): c.setFillColor(HexColor(color))
def box(x,y,w,h,col,r=12):
    fill(col); c.roundRect(x,H-y-h,w,h,r,fill=1,stroke=0)
def text(x,y,s,size=15,b=False,col=ink,center=False):
    fill(col); c.setFont('B' if b else 'A',size)
    length = c.stringWidth(s, 'B' if b else 'A',size)
    assert x+length*(.5 if center else 1)<W-12, s
    (c.drawCentredString if center else c.drawString)(x,H-y,s)
def para(x,y,w,s,size=15,col=ink,limit=800):
    p=Paragraph(s,ParagraphStyle('copy',fontName='A',fontSize=size,leading=size*1.32,textColor=HexColor(col)))
    _,h=p.wrap(w,H)
    assert y+h<=limit, (page,s,y+h,limit)
    p.drawOn(c,x,H-y-h)
    return y+h
def line(x,y,X,Y,col=muted,width=2):
    c.setStrokeColor(HexColor(col)); c.setLineWidth(width); c.line(x,H-y,X,H-Y)
def arrow(x,y,X,col=purple):
    line(x,y,X,y,col,3); line(X-8,y-7,X,y,col,3); line(X-8,y+7,X,y,col,3)
def head(n,who,title,desc,color=purple):
    global page,accent
    page=n;accent=color
    c.bookmarkPage('p'+str(n));c.addOutlineEntry(title,'p'+str(n))
    text(40,44,'Revenant',17,True)
    text(405,44,who,14,True,color)
    line(40,60,555,60,'#D6D7E1',1)
    text(40,107,title,28,True)
    para(40,123,515,desc,15,muted,190)
    line(40,800,555,800,'#D6D7E1',1)
    text(40,822,'Revenant 1.3    /    Guía de instalación y uso',11,False,muted)
    text(520,822,f'{n} / 8',12,True)
def step(n,y,title,body,end,col=None):
    col=col or accent
    box(40,y,28,28,col,14);text(54,y+20,str(n),15,True,'#FFFFFF',True)
    text(81,y+20,title,17,True,col)
    return para(81,y+32,468,body,15,limit=end)
def note(y,body,end=785):
    box(40,y,515,end-y,lilac if accent==purple else mint)
    para(56,y+12,482,body,14,limit=end-7)
def shot(name,x,y,w):
    from reportlab.lib.utils import ImageReader
    im=ImageReader(str(root/(name+'.png')))
    iw,ih=im.getSize();c.drawImage(im,x,H-y-w*ih/iw,w,w*ih/iw,mask='auto')
def mac(x,y,laptop=False):
    c.saveState();c.translate(x,H-y);c.scale(1,-1)
    def rect(a,b,w,h,r,col):
        fill(col);c.roundRect(a,b,w,h,r,fill=1,stroke=0)
    if laptop:
        rect(-85,22,170,109,8,ink);rect(-98,130,196,7,3,'#82849B')
        c.translate(0,22);c.scale(.85,.96)
    else:
        rect(-16,113,32,20,2,'#9CA0AF');rect(-40,132,80,5,2,'#74778F')
        rect(-100,0,200,119,9,'#AEB1BE');rect(-100,0,200,111,8,ink)
    rect(-94,6,188,99,4,'#C9BBFF' if laptop else '#9BEADB')
    fill('#FFFDF4');c.circle(-42 if laptop else 46,40,18,stroke=0,fill=1)
    for i,col in enumerate((['#8769E9','#422790'] if laptop else ['#21AB97','#075A61'])):
        fill(col);p=c.beginPath();p.moveTo(-94,51+35*i)
        p.curveTo(-25,38+46*i,25,88-35*i,94,83-35*i)
        p.lineTo(94,105);p.lineTo(-94,105);p.close();c.drawPath(p,fill=1,stroke=0)
    c.restoreState()
def folder(x,y):
    box(x+3,y,38,19,'#58A9DE',4);box(x,y+9,78,48,'#58A9DE',6);box(x,y+15,78,42,'#79C8FF',6)
def file(x,y):
    box(x,y,44,56,'#FFFFFF',5)
    for i in range(3): line(x+8,y+16+10*i,x+35,y+16+10*i,purple,3)
def usb(x,y):
    box(x+52,y+5,29,25,'#A0A7BB',2);box(x,y,59,35,purple,9)
    for i in range(2):box(x+67,y+10+i*10,6,5,ink,1)
    box(x+8,y+11,13,13,lilac,6)
def end(): c.showPage()

head(1,'Los dos Macs','Tu iMac como segunda pantalla','El Mac nuevo hace el trabajo. El iMac muestra otra parte del escritorio o una copia de lo que ves. Usa esta guía con los dos equipos encendidos.')
box(40,188,249,230,lilac);box(305,188,250,230,mint)
mac(164,202,True);mac(430,202)
for x,name,app,col in [(164,'Mac nuevo','Revenant',purple),(430,'iMac','Revenant Receptor',green)]:
    text(x,371,name,19,True,col,True);text(x,396,app,15,True,ink,True)
step(1,445,'Comprueba los dos equipos','Abre el menú de la manzana y elige <b>Acerca de este Mac</b>. En un Mac Intel, necesitas Catalina (10.15) para enviar la imagen y Mojave (10.14.4) para recibirla, o versiones posteriores. Con chip de Apple, basta con Big Sur (11) o posterior en ambos casos.',584)
step(2,586,'Elige cómo conectarlos','Une los dos Macs con un cable de red Ethernet. Si el portátil no tiene esa entrada, usa un adaptador USB a Ethernet. También puedes conectar ambos a la misma red Wi-Fi.',711)
note(713,'<b>Para la primera vez</b>, prepara una memoria USB privada o usa AirDrop. Si ya usas Revenant, pasa directamente a la página 7.')
end()

head(2,'Mac nuevo','Descarga las dos aplicaciones','Solo necesitas descargar un archivo. Si prefieres usar una memoria USB, déjala conectada al Mac nuevo hasta terminar la página 3.')
box(40,183,515,58,purple)
text(297,219,'Ver las descargas de Revenant',18,True,'#FFFFFF',True)
c.linkURL(urls,(40,H-241,555,H-183),relative=0)
para(40,249,515,'En <b>github.com/felipebasurto/revenant/releases</b>, busca el ZIP de la versión 1.3 en <b>Assets</b>. Si ya lo tienes, sigue con el paso 1.',13,muted)
step(1,308,'Abre el ZIP','Abre <b>Descargas</b> en Finder y haz doble clic en <b>Revenant-1.3.zip</b>. Si ya ves la carpeta Revenant-1.3, ábrela.',403)
box(40,411,515,117,pale)
file(100,429);arrow(163,457,245);file(284,429);arrow(366,457,423);folder(448,429)
for x,s in [(122,'Revenant-1.3.zip'),(306,'Revenant.app'),(487,'Aplicaciones')]:text(x,511,s,13,True,ink,True)
step(2,546,'Instala Revenant en este Mac','Arrastra <b>Revenant</b> a <b>Aplicaciones</b> en la barra lateral de Finder. Abre Aplicaciones y haz doble clic en Revenant. Si macOS pide confirmación, elige <b>Abrir</b>.',657)
step(3,668,'Prepara la copia para el iMac','Copia el <b>ZIP completo</b> en la memoria USB. Si prefieres AirDrop, en Finder haz clic derecho en el ZIP, elige <b>Compartir</b> y después <b>AirDrop</b>. Selecciona tu iMac y acepta allí la transferencia.',790)
end()

head(3,'Mac nuevo','Envía la invitación','Puedes crear la invitación antes de abrir el receptor. Envíala solo a tu iMac. Elige una de estas dos formas.')
shot('enlazar',82,179,432)
step('A',503,'Con memoria USB','Pulsa <b>Guardar en USB…</b>. Selecciona tu memoria en la barra lateral y pulsa <b>Guardar invitación</b>. Comprueba que contiene el ZIP y <b>Enlazar.revenant</b>. Expúlsala desde Finder y llévala al iMac.',621)
step('B',633,'Con AirDrop','Activa Wi-Fi y Bluetooth en ambos equipos. Pulsa <b>Enviar por AirDrop…</b>, elige tu iMac y acepta allí el archivo. Lo encontrarás en <b>Descargas</b>.',734)
note(738,'<b>¿Ya aparece «Conectado»?</b> Conserva el enlace y ve a la página 6.')
end()

head(4,'iMac','Abre Revenant Receptor','Trabaja ahora en el ordenador que vas a usar como pantalla. Entra en tu cuenta de usuario y conecta la memoria USB si la has usado.',green)
box(40,189,515,134,mint)
usb(72,235);arrow(176,252,238,green);file(266,220);arrow(342,252,399,green)
c.saveState();c.translate(470,H-210);c.scale(.55,.55);mac(0,H);c.restoreState()
for x,s in [(112,'USB o AirDrop'),(288,'Enlazar.revenant'),(470,'iMac')]:text(x,304,s,13,True,green,True)
step(1,352,'Instala la app del iMac','Busca el ZIP en el USB o en Descargas y cópialo al escritorio. Haz doble clic y abre la carpeta. Arrastra <b>Revenant Receptor</b> a <b>Aplicaciones</b>.',462)
step(2,478,'Elige la invitación','En Aplicaciones, haz doble clic en <b>Revenant Receptor</b>. En la ventana «Enlazar este Mac», busca el USB o Descargas y selecciona <b>Enlazar.revenant</b>. Pulsa <b>Enlazar</b>.',594)
step(3,603,'Confirma y deja la app abierta','Cuando veas «Este Mac está listo», pulsa <b>Continuar</b>. Si se te pregunta por las conexiones entrantes, permite las de Revenant Receptor.',706)
note(712,'<b>Guarda el enlace en privado.</b> Borra las copias de Enlazar.revenant del USB y de Descargas. Quien tenga el archivo podrá conectarse.')
end()

head(5,'Mac nuevo','Permite mostrar la pantalla','Vuelve al Mac nuevo. macOS puede pedirte estos permisos antes de que termines el enlace. Si ya se ve el escritorio, pasa a la página siguiente.')
shot('permiso',124,175,347)
step(1,537,'Permite la grabación de pantalla','Pulsa <b>Abrir Ajustes</b>. Activa <b>Revenant</b> en Grabación de pantalla. En Catalina, Big Sur y Monterey, busca Seguridad y privacidad → Privacidad. Si macOS lo pide, cierra la app y vuelve a abrirla.',653)
step(2,660,'Permite el acceso a la red local','Si macOS pregunta si Revenant puede buscar dispositivos en la red local, pulsa <b>Permitir</b>. Haz lo mismo en el iMac si te lo pide.',744)
para(40,753,514,'<b>Listo</b> cuando veas «Conectado por cable» o «Conectado por Wi-Fi».',14,green)
end()
head(6,'Mac nuevo','Elige qué ver en el iMac','Prueba primero «La misma imagen». En Catalina, Big Sur y Monterey verás botones de texto en vez de los dibujos de las dos pantallas.')
shot('ajustes',116,178,363)
step(1,556,'Para tener más espacio','Elige <b>Pantalla extra</b>. Si el iMac está a tu derecha, marca <b>Derecha</b>. Arrastra una ventana por la barra superior hasta cruzar el borde derecho del Mac nuevo. Haz el recorrido inverso para traerla de vuelta.',682)
step(2,688,'Para oír el sonido en el iMac','Activa <b>Sonido en el otro Mac</b>. Necesitas macOS 14.2 o posterior en el Mac nuevo. Con auriculares o durante una llamada, el sonido se queda en el Mac nuevo.',793)
end()

head(7,'Los dos Macs','Pausa, vuelve y actualiza','Al pausar podrás usar el iMac por separado. Tus Macs seguirán enlazados. No hace falta enviar otra invitación.')
box(40,187,515,108,pale)
box(65,205,96,65,'#D6D5E4',10);box(65,202,96,63,'#FFFFFF',10);text(113,241,'esc',22,True,ink,True)
arrow(182,238,238);text(262,232,'Teclado del iMac',18,True,green);text(262,258,'Recupera su escritorio.',15)
step(1,316,'En el iMac, pulsa Esc','Está arriba a la izquierda del teclado. El escritorio del iMac vuelve a aparecer y Revenant queda en pausa.',400,green)
step(2,414,'En el Mac nuevo, pulsa Reanudar','Si has cerrado la ventana, pulsa el icono del monitor en la barra superior y elige <b>Abrir Revenant…</b>. Tras reiniciar, abre primero Revenant Receptor en el iMac y después Revenant en el Mac nuevo.',538)
step(3,548,'En el Mac nuevo, busca actualizaciones','Pulsa el icono de Revenant en la barra superior y elige <b>Buscar actualizaciones…</b>. También está en <b>Más opciones</b>. Si hay una nueva versión, pulsa <b>Ver descarga en GitHub</b> y descarga el ZIP.',664)
note(676,'<b>Para actualizar</b>, usa el ZIP de la página 2. Cierra ambas apps y sustituye cada una en Aplicaciones. Si instalaste el receptor para la pantalla de inicio de sesión, consulta la instalación avanzada del README antes de cambiarlo.',789)
end()

head(8,'Los dos Macs','Si algo no funciona','Busca lo que ves en pantalla. Mira la columna de la izquierda para saber en qué ordenador hacer el cambio.')
for y,who,title,body,col in [
    (190,'iMac','No sale la ventana para enlazar','Si ya estaba enlazado, el receptor se queda esperando. Abre Revenant en el Mac nuevo. Si es la primera vez, comprueba que abriste <b>Revenant Receptor</b>.',green),
    (302,'Mac nuevo','Sigue buscando','Enciende el iMac y abre el receptor. Comprueba los dos extremos del cable o usa la misma Wi-Fi. Si aparece <b>Buscar automáticamente</b>, púlsalo.',purple),
    (415,'iMac','No encuentro Enlazar.revenant','Busca en Descargas o en la memoria USB. Si falta, pulsa <b>Enlazar otro Mac</b> en el Mac nuevo. Si no ves el botón, abre <b>Más opciones</b>. Repite la página 3.',green),
    (528,'Mac nuevo','Solo veo el fondo de escritorio','Has ampliado el escritorio. Arrastra una ventana hacia el iMac o pulsa <b>La misma imagen</b>. Si no aparece nada, comprueba los permisos de la página 5.',purple),
    (642,'Mac nuevo','La letra es demasiado pequeña','Abre <b>Más opciones</b>. En <b>Tamaño del texto</b> elige <b>Grande</b> o <b>Muy grande</b>. La pantalla puede apagarse unos instantes al cambiar de tamaño.',purple)]:
    text(40,y,who,14,True,col);text(147,y,title,16,True)
    para(147,y+11,407,body,14,limit=y+94)
    line(40,y+91,555,y+91,'#E1E0EA',1)
text(40,768,'Ayuda y avisos de problemas en GitHub',15,True,purple)
c.linkURL('https://github.com/felipebasurto/revenant/issues',(40,H-778,365,H-748),relative=0)
end()
c.save()
