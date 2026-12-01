/**
 * Export Still's accepted flower/stars identity to consumer-specific resources.
 * Artwork is retained in masters; this pipeline only crops safe transparent
 * margins, resamples, encodes containers, and renders the optical micro SVG.
 * Usage: node scripts/prepare_brand.mjs [--check]
 */
import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {createHash} from 'node:crypto';
import {createRequire} from 'node:module';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const require=createRequire(path.join(root,'website/package.json'));
const sharp=require('sharp');
const dir=path.join(root,'assets/brand/system');
const outputs=new Map();
const put=(name,data)=>outputs.set(path.join(root,name),data);
const master=await fs.readFile(path.join(dir,'masters/app-icon.png'));
const light=await fs.readFile(path.join(dir,'masters/wordmark-light.png'));
const dark=await fs.readFile(path.join(dir,'masters/wordmark-dark.png'));
const micro=await fs.readFile(path.join(dir,'still-micro.svg'));
const symbolic=await fs.readFile(path.join(dir,'still-symbolic.svg'));
const windowsSizes=[16,20,24,32,40,48,64,96,128,256];
const macSizes=[16,32,64,128,256,512,1024];
async function icon(size){
  return sharp(size<=64?micro:master).resize(size,size).png().toBuffer();
}
async function wordmark(input,width){
  // Masters are already optically centered and full-bleed (1248x713) so edge-extending
  // terminal strokes reach cleanly across Dock and header containers without shifting.
  return sharp(input).resize({width}).png().toBuffer();
}
function ico(frames){
 const head=Buffer.alloc(6+16*frames.length);head.writeUInt16LE(1,2);head.writeUInt16LE(frames.length,4);
 let offset=head.length;
 frames.forEach(([size,png],i)=>{const o=6+i*16;head[o]=size%256;head[o+1]=size%256;head.writeUInt16LE(1,o+4);head.writeUInt16LE(32,o+6);head.writeUInt32LE(png.length,o+8);head.writeUInt32LE(offset,o+12);offset+=png.length;});
 return Buffer.concat([head,...frames.map(f=>f[1])]);
}
function icns(frames){
 const slots=[['icp4',16],['ic11',32],['icp5',32],['ic12',64],['ic07',128],['ic13',256],['ic08',256],['ic14',512],['ic09',512],['ic10',1024]];
 const chunks=slots.map(([kind,size])=>{const png=frames.get(size),h=Buffer.alloc(8);h.write(kind);h.writeUInt32BE(png.length+8,4);return Buffer.concat([h,png]);});
 const h=Buffer.alloc(8);h.write('icns');h.writeUInt32BE(8+chunks.reduce((a,c)=>a+c.length,0),4);return Buffer.concat([h,...chunks]);
}
for(const size of [16,20,24,32,40,48,64,96,128,180,192,256,512,1024]) put('assets/brand/system/icons/still-'+size+'.png',await icon(size));
const lightPng=await wordmark(light,1248),darkPng=await wordmark(dark,1248);
put('assets/brand/system/still-wordmark-light.png',lightPng);
put('assets/brand/system/still-wordmark-dark.png',darkPng);
put('assets/brand/system/still-app-icon.png',await icon(1024));
function rasterSvg(data,width,height,label='Still'){
 return Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" width="'+width+'" height="'+height+'" viewBox="0 0 '+width+' '+height+'"><title>'+label+'</title><image width="'+width+'" height="'+height+'" href="data:image/png;base64,'+data.toString('base64')+'"/></svg>\n');
}
// Compatibility URLs: embedded raster, never a claim of vector source artwork.
put('assets/brand/still-icon.svg',rasterSvg(await icon(1024),1024,1024));
put('website/public/assets/still-favicon.svg',micro);
put('website/public/assets/still-mark.svg',micro);
put('website/public/assets/still-wordmark.svg',rasterSvg(lightPng,1248,713));
put('apps/docs/src/assets/still-logo-light.svg',rasterSvg(lightPng,1248,713));
put('apps/docs/src/assets/still-logo-dark.svg',rasterSvg(darkPng,1248,713));
const winFrames=await Promise.all(windowsSizes.map(async s=>[s,await icon(s)]));
put('apps/wallpaper-flutter/windows/runner/resources/app_icon.ico',ico(winFrames));
put('assets/brand/system/native/Still.ico',ico(winFrames));
const macFrames=new Map(await Promise.all(macSizes.map(async s=>[s,await icon(s)])));
for(const [size,png] of macFrames) put('apps/wallpaper-flutter/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_'+size+'.png',png);
put('packaging/macos/Still.icns',icns(macFrames));
put('assets/brand/system/native/Still.icns',icns(macFrames));
put('packaging/linux/com.still.app.png',await icon(256));
put('packaging/linux/com.still.app-symbolic.svg',symbolic);
put('assets/brand/still-icon-small.svg',micro);
put('assets/brand/still-symbolic.svg',symbolic);
for(const [theme,color] of [['light','#63564a'],['dark','#f6f3ed']]) for(const size of [16,32]){
 put('assets/brand/tray-'+theme+'-'+size+'.png',await sharp(Buffer.from(symbolic.toString().replace('currentColor',color))).resize(size,size).png().toBuffer());
}
const web='website/public/assets/brand/';
for(const scale of [1,2]){
 put('apps/wallpaper-flutter/macos/Runner/Assets.xcassets/TrayIcon.imageset/tray-'+scale+'x.png',await sharp(Buffer.from(symbolic.toString().replace('currentColor','#000000'))).resize(18*scale,18*scale).png().toBuffer());
}
put('apps/wallpaper-flutter/macos/Runner/Assets.xcassets/TrayIcon.imageset/Contents.json',Buffer.from(JSON.stringify({images:[{filename:'tray-1x.png',idiom:'mac',scale:'1x'},{filename:'tray-2x.png',idiom:'mac',scale:'2x'}],info:{author:'xcode',version:1},properties:{'template-rendering-intent':'template'}},null,2)+'\n'));
put('apps/wallpaper-flutter/assets/brand/tray.png',await icon(32));
put(web+'wordmark-light.png',lightPng);put(web+'wordmark-dark.png',darkPng);
put(web+'app-icon.png',await icon(512));
put(web+'app-icon.webp',await sharp(await icon(512)).webp({quality:92,effort:4}).toBuffer());
for(const [theme,png] of [['light',lightPng],['dark',darkPng]]) for(const width of [360,720]){
 put(web+'wordmark-'+theme+'-'+width+'.webp',await sharp(png).resize({width}).webp({quality:94,effort:4}).toBuffer());
}
put(web+'micro.svg',micro);put(web+'symbolic.svg',symbolic);
put(web+'favicon.ico',ico(winFrames.filter(f=>f[0]<=48)));
for(const size of [16,32,180,192,512]) put(web+'icon-'+size+'.png',await icon(size));
put(web+'site.webmanifest',Buffer.from(JSON.stringify({name:'Still',short_name:'Still',icons:[{src:'/assets/brand/icon-192.png',sizes:'192x192',type:'image/png'},{src:'/assets/brand/icon-512.png',sizes:'512x512',type:'image/png'}],theme_color:'#f3eee5',background_color:'#fcfbf8',display:'standalone',start_url:'/'},null,2)+'\n'));
put('apps/wallpaper-flutter/assets/brand/wordmark-light.png',lightPng);
put('apps/wallpaper-flutter/assets/brand/wordmark-dark.png',darkPng);
put('apps/wallpaper-flutter/assets/brand/app-icon.png',await icon(256));
put('apps/docs/src/assets/still-logo-light.png',lightPng);
put('apps/docs/src/assets/still-logo-dark.png',darkPng);
put('apps/docs/src/assets/still-app-icon.png',await icon(512));
put('apps/docs/public/favicon.svg',micro);
for(const section of ['login','account']){
 const base='deploy/still-production/keycloak-themes/still/'+section+'/resources/img/';
 put(base+'still-wordmark.png',await sharp(lightPng).resize({width:480}).png().toBuffer());
 put(base+'still-wordmark.svg',rasterSvg(lightPng,1248,713));
 put(base+'still-mark.svg',micro);
 put(base+'favicon.ico',ico(winFrames.filter(f=>f[0]<=48)));
}
// Social share uses the same accepted icon, real typography and quiet surfaces.
for(const [locale,tagline] of [['en','A personal gallery for your desktop.'],['zh','让喜欢的画面，留在日常。']]){
 const background=Buffer.from('<svg width="1200" height="630" xmlns="http://www.w3.org/2000/svg"><rect width="1200" height="630" fill="#f5f2eb"/><text x="520" y="480" font-size="28" font-family="Segoe UI,Microsoft YaHei,sans-serif" fill="#63564a">'+tagline+'</text></svg>');
 const png=await sharp(background).composite([{input:await icon(344),left:100,top:143},{input:await wordmark(light,490),left:500,top:130}]).png().toBuffer();
 put('website/public/assets/og-cover'+(locale==='zh'?'-zh':'')+'.png',png);
 put('assets/brand/system/share-'+locale+'.png',png);
 put(web+'share-'+locale+'.png',png);
}
const manifest=[...outputs].map(([file,data])=>({path:path.relative(root,file).replaceAll('\\','/'),bytes:data.length,sha256:createHash('sha256').update(data).digest('hex')}));
put('assets/brand/system/manifest.json',Buffer.from(JSON.stringify({version:'editorial-v5-20261201',smallIconMax:64,wordmarkMinimumWidth:96,files:manifest},null,2)+'\n'));
const check=process.argv.includes('--check');
for(const [file,data] of outputs){
 if(check){const existing=await fs.readFile(file).catch(()=>null);if(!existing?.equals(data))throw new Error('Missing or stale brand resource: '+path.relative(root,file));}
 else{await fs.mkdir(path.dirname(file),{recursive:true});await fs.writeFile(file,data);}
}
console.log((check?'Verified ':'Exported ')+outputs.size+' consistent brand resources.');

