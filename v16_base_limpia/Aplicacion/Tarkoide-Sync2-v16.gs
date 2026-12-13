// Tarkoide Sync 2.0 / Preview 16. Replace only Sync2.gs in the existing bound project.
// No web app, no public endpoint. Only dedicated tabs; no raw logs or credentials.
const T2_HEADERS = {
  T2_Eventos: ['EventoID','PerfilHuella','Modo','MisionID','Tipo','Evento','FechaLog','BaseTemporal','PrimeraImportacionUTC','SnapshotSHA256'],
  T2_Rutas: ['ClaveRuta','EventoID','BaseProvisionalID','CategoriaRuta','PrimeraImportacionUTC','SnapshotSHA256'],
  T2_Importaciones: ['SnapshotSHA256','CoreSHA256','RegistroSHA256','TotalSnapshot','EventosNuevos','RutasNuevas','ImportadoUTC','CiclosJSON']
};
const T2_FILE = /^tarkoide2-seguimiento-([0-9a-f]{64})\.json$/;
const T2_HEX = /^[0-9a-f]{64}$/;
const T2_MODOS = ['Regular','PvpSeason'];
const T2_RUTAS = ['Regular base provisional','Seasonal base provisional','Pendiente Regular','Identidad ajena','Apertura pendiente','Fecha no verificable','Fecha futura','Evidencia anterior pendiente','Intervalo cerrado','Identidad anterior fuera de ciclo','Seasonal nuevo candidato'];
const T2_DATE = /^\d{4}[-.]\d{2}[-.]\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d{1,7})?\s*(?:Z|[+-]\d{2}:\d{2})?$/;
function t2Check_(ok, msg) { if (!ok) throw new Error(msg); }
function t2Keys_(o, keys) { return o && typeof o==='object' && !Array.isArray(o) && Object.keys(o).sort().join('|')===keys.slice().sort().join('|'); }
function t2Hex_(x) { return typeof x==='string' && T2_HEX.test(x); }
function t2Validate_(d) {
  t2Check_(t2Keys_(d,['Esquema','Tipo','CoreSHA256','RegistroSHA256','TotalEventos','Ciclos','Eventos','Nota']), 'Esquema de documento');
  t2Check_(d.Esquema===1 && d.Tipo==='Tarkoide evidencia local para sincronizacion futura' && t2Hex_(d.CoreSHA256) && t2Hex_(d.RegistroSHA256), 'Cabecera invalida');
  t2Check_(d.Nota==='Eventos historicos, no estados actuales. Sin datos de objetivos parciales ni capturas. No se envian datos.', 'Contrato de exportacion');
  t2Check_(Array.isArray(d.Eventos) && d.Eventos.length===d.TotalEventos && d.TotalEventos>0 && d.TotalEventos<=50000, 'Conteo invalido');
  t2Check_(Array.isArray(d.Ciclos) && d.Ciclos.length===3, 'Registro de ciclos invalido');
  const cycles=new Map(), ids=new Set(), counts=new Map(), modes=new Map();
  for (const c of d.Ciclos) {
    t2Check_(t2Keys_(c,['Id','Modo','Nombre','Estado','EventosBase','Habilitado']), 'Campos ciclo');
    t2Check_(typeof c.Id==='string' && /^[0-9a-f]{32}$/.test(c.Id) && !cycles.has(c.Id) && T2_MODOS.includes(c.Modo), 'ID de ciclo');
    t2Check_(['Permanente - base historica','Seasonal - base anterior','Seasonal - siguiente'].includes(c.Nombre) && ['Base provisional','Archivado provisional','Pendiente de apertura','Activo confirmado'].includes(c.Estado) && Number.isSafeInteger(c.EventosBase) && c.EventosBase>=0 && typeof c.Habilitado==='boolean', 'Datos ciclo');
    cycles.set(c.Id,c); counts.set(c.Id,0);
  }
  for (const e of d.Eventos) {
    t2Check_(t2Keys_(e,['EventoID','Perfil','Modo','MisionID','Tipo','Evento','FechaLog','BaseTemporal','CicloVerificado','BaseProvisionalID','CategoriaRuta']), 'Campos evento');
    t2Check_(t2Hex_(e.EventoID) && !ids.has(e.EventoID) && t2Hex_(e.Perfil) && T2_MODOS.includes(e.Modo) && typeof e.MisionID==='string' && /^[0-9a-f]{24}$/.test(e.MisionID), 'Identificadores evento');
    t2Check_(!modes.has(e.Perfil) || modes.get(e.Perfil)===e.Modo, 'Modo de perfil inconsistente'); modes.set(e.Perfil,e.Modo);
    t2Check_([10,11,12].includes(e.Tipo) && e.Evento===({10:'Aceptada',11:'Fallida',12:'Completada'})[e.Tipo], 'Tipo evento');
    t2Check_(typeof e.FechaLog==='string' && T2_DATE.test(e.FechaLog) && ['Local','UTC','No verificable'].includes(e.BaseTemporal), 'Fecha o base temporal');
    t2Check_(e.CicloVerificado===null && T2_RUTAS.includes(e.CategoriaRuta), 'Ruta no admitida');
    const base=e.BaseProvisionalID, isBase=['Regular base provisional','Seasonal base provisional'].includes(e.CategoriaRuta);
    t2Check_(isBase === (base!==null), 'Ruta base incoherente');
    if (base!==null) {
      t2Check_(cycles.has(base) && cycles.get(base).Modo===e.Modo && e.CategoriaRuta===(e.Modo==='Regular'?'Regular base provisional':'Seasonal base provisional'), 'Ciclo base no valido');
      counts.set(base,counts.get(base)+1);
    }
    ids.add(e.EventoID);
  }
  for (const c of cycles.values()) t2Check_(counts.get(c.Id)===c.EventosBase,'Conteo base incoherente');
  return d;
}
function t2Index_(rows, name) {
  const m=new Map(); for(const r of rows){t2Check_(r[0] && !m.has(r[0]),'Clave duplicada o vacia en '+name);m.set(r[0],r);} return m;
}
function t2Plan_(doc, hash, utc, events, routes) {
  const newEvents=[],newRoutes=[];
  for(const e of doc.Eventos){
    const row=[e.EventoID,e.Perfil,e.Modo,e.MisionID,String(e.Tipo),e.Evento,e.FechaLog,e.BaseTemporal,utc,hash];
    if(events.has(e.EventoID)) t2Check_(JSON.stringify(events.get(e.EventoID).slice(0,8))===JSON.stringify(row.slice(0,8)),'Conflicto de evento existente');
    else newEvents.push(row);
    const base=e.BaseProvisionalID||'', key=[e.EventoID,base,e.CategoriaRuta].join('|');
    const rr=[key,e.EventoID,base,e.CategoriaRuta,utc,hash];
    if(routes.has(key)) t2Check_(JSON.stringify(routes.get(key).slice(0,4))===JSON.stringify(rr.slice(0,4)),'Conflicto de ruta existente');
    else newRoutes.push(rr);
  }
  return {newEvents,newRoutes};
}
function t2Digest_(bytes) {return Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256,bytes).map(b=>(b&255).toString(16).padStart(2,'0')).join('');}
function t2ReadSheet_(sheet,name) {
  const h=T2_HEADERS[name];
  t2Check_(sheet && sheet.getLastRow()>=1 && sheet.getLastColumn()===h.length,'Pestana ausente o incompatible: '+name);
  t2Check_(JSON.stringify(sheet.getRange(1,1,1,h.length).getDisplayValues()[0])===JSON.stringify(h),'Cabecera incompatible: '+name);
  return sheet.getLastRow()>1 ? sheet.getRange(2,1,sheet.getLastRow()-1,h.length).getDisplayValues() : [];
}
function t2Append_(sheet,rows) {
  if(!rows.length)return;
  const first=sheet.getLastRow()+1, last=first+rows.length-1;
  if(last>sheet.getMaxRows())sheet.insertRowsAfter(sheet.getMaxRows(),last-sheet.getMaxRows());
  const r=sheet.getRange(first,1,rows.length,rows[0].length);
  r.setNumberFormat('@');r.setValues(rows);SpreadsheetApp.flush();
  t2Check_(JSON.stringify(r.getDisplayValues())===JSON.stringify(rows),'Lectura de verificacion no coincide');
}
// Run once, from the bound project's editor. Change only this input if using another account.
function t2Configurar() {
  const ui=SpreadsheetApp.getUi();
  const answer=ui.prompt('Tarkoide 2.0','Pega el ID o URL de tu carpeta privada TarkoideSync en Drive.',ui.ButtonSet.OK_CANCEL);
  if(answer.getSelectedButton()!==ui.Button.OK)return;
  const raw=answer.getResponseText().trim(), match=raw.match(/\/folders\/([\w-]+)/), id=match?match[1]:raw;
  t2Check_(/^[\w-]{10,}$/.test(id),'ID de carpeta invalido');
  DriveApp.getFolderById(id).getName();
  const ss=SpreadsheetApp.getActiveSpreadsheet();t2Check_(ss,'Abrir desde la planilla vinculada');
  const lock=LockService.getScriptLock();lock.waitLock(30000);
  try{
    const props=PropertiesService.getScriptProperties(), old=props.getProperty('T2_FOLDER');
    t2Check_(!old || old===id,'Ya configurado con otra carpeta; no mezclar fuentes sin revision');
    t2Check_(!props.getProperty('T2_SHEET') || props.getProperty('T2_SHEET')===ss.getId(),'Destino distinto del configurado');
    for(const name of Object.keys(T2_HEADERS)){const sheet=ss.getSheetByName(name);if(sheet)t2ReadSheet_(sheet,name);}
    for(const [name,h] of Object.entries(T2_HEADERS)){
      if(ss.getSheetByName(name))continue;
      const s=ss.insertSheet(name);s.getRange(1,1,1,h.length).setValues([h]).setFontWeight('bold').setBackground('#26332f').setFontColor('#ffffff');s.setFrozenRows(1);
    }
    props.setProperties({T2_FOLDER:id,T2_SHEET:ss.getId()});
  }finally{lock.releaseLock();}
  ui.alert('Configurado. Ejecuta t2Importar para verificar la primera recepcion. Aun no hay activador automatico.');
}
function t2Importar(){
  const lock=LockService.getScriptLock();if(!lock.tryLock(1000)){console.log('T2 ocupado; reintentar.');return;}
  try{
    const p=PropertiesService.getScriptProperties(), folder=p.getProperty('T2_FOLDER'), id=p.getProperty('T2_SHEET');
    t2Check_(folder&&id,'Ejecutar t2Configurar primero');
    const ss=SpreadsheetApp.openById(id), sh={};for(const n of Object.keys(T2_HEADERS))sh[n]=ss.getSheetByName(n);
    const events=t2Index_(t2ReadSheet_(sh.T2_Eventos,'T2_Eventos'),'eventos'),routes=t2Index_(t2ReadSheet_(sh.T2_Rutas,'T2_Rutas'),'rutas'),done=t2Index_(t2ReadSheet_(sh.T2_Importaciones,'T2_Importaciones'),'importaciones');
    const files=DriveApp.getFolderById(folder).getFiles(), start=Date.now();let ok=0,bad=0;
    while(files.hasNext()&&ok<10&&Date.now()-start<210000){
      const f=files.next(),m=T2_FILE.exec(f.getName());if(!m||done.has(m[1]))continue;
      let doc, plan;const hash=m[1],utc=new Date().toISOString();
      try{
        t2Check_(f.getSize()<=25*1024*1024,'Archivo demasiado grande');
        const blob=f.getBlob();t2Check_(t2Digest_(blob.getBytes())===hash,'SHA256 no coincide');
        doc=t2Validate_(JSON.parse(blob.getDataAsString('UTF-8')));plan=t2Plan_(doc,hash,utc,events,routes);
      }catch(e){bad++;console.warn('T2 rechazado '+hash.substring(0,12)+': '+(e instanceof SyntaxError?'JSON invalido':e.message));continue;}
      // No catch here: any write failure aborts this run. Next run rebuilds indexes from sheets.
      t2Append_(sh.T2_Eventos,plan.newEvents);for(const r of plan.newEvents)events.set(r[0],r);
      t2Append_(sh.T2_Rutas,plan.newRoutes);for(const r of plan.newRoutes)routes.set(r[0],r);
      const receipt=[hash,doc.CoreSHA256,doc.RegistroSHA256,String(doc.TotalEventos),String(plan.newEvents.length),String(plan.newRoutes.length),utc,JSON.stringify(doc.Ciclos)];
      t2Append_(sh.T2_Importaciones,[receipt]);done.set(hash,receipt);ok++;
    }
    const syncFolder=DriveApp.getFolderById(folder);
    try { t16Receipts_(syncFolder,events,routes,done); } catch(e) { console.warn('T16 recibos pendientes: '+e.message); }
    try { t16Names_(ss,syncFolder,events); } catch(e) { console.warn('T16 nombres pendientes: '+e.message); }
    console.log('T2: snapshots importados='+ok+' | eventos unicos='+events.size+' | rutas='+routes.size+' | rechazados='+bad);
    return {snapshots:ok,importaciones:done.size,eventos:events.size,rutas:routes.size,rechazados:bad};
  }finally{lock.releaseLock();}
}
function t2Activar(){
  const result=t2Importar();t2Check_(result&&result.importaciones>0&&result.eventos>0&&result.rechazados===0,'Primera recepcion no verificada o hay rechazos');
  const lock=LockService.getScriptLock();lock.waitLock(30000);
  try{if(!ScriptApp.getProjectTriggers().some(t=>t.getHandlerFunction()==='t2Importar'))ScriptApp.newTrigger('t2Importar').timeBased().everyMinutes(5).create();}finally{lock.releaseLock();}
  console.log('T2: activador de 5 minutos instalado (frecuencia aproximada).');
}
function t2Desactivar(){for(const t of ScriptApp.getProjectTriggers())if(t.getHandlerFunction()==='t2Importar')ScriptApp.deleteTrigger(t);console.log('T2: activador desactivado; datos conservados.');}

// Preview 16: additive name projection and receipt. Existing T2 raw tables unchanged.
const T16_FILE = /^tarkoide2-nombres-(regular|pvp-season|pve)-(\d{8}T\d{9}Z)-([0-9a-f]{64})\.json$/;
const T16_HEADERS = ['Modo','MisionID','Nombre','Vinculo','ModoFuente','CatalogoUTC','CatalogoSHA256'];
function t16Catalog_(doc,m) {
  t2Check_(t2Keys_(doc,['Esquema','Modo','Fuente','CapturadoUTC','Misiones']) && doc.Esquema===1 && doc.Modo===m[1] && doc.Fuente==='https://json.tarkov.dev','Catalogo: contrato');
  t2Check_(typeof doc.CapturadoUTC==='string' && /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/.test(doc.CapturadoUTC) && new Date(doc.CapturadoUTC).toISOString()===doc.CapturadoUTC && doc.CapturadoUTC.replace(/[-:.]/g,'')===m[2],'Catalogo: fecha');
  t2Check_(Array.isArray(doc.Misiones)&&doc.Misiones.length>0&&doc.Misiones.length<=10000,'Catalogo: conteo');
  const names=new Map();
  for(const q of doc.Misiones){t2Check_(t2Keys_(q,['Id','Nombre'])&&typeof q.Id==='string'&&/^[0-9a-f]{24}$/.test(q.Id)&&!names.has(q.Id)&&typeof q.Nombre==='string'&&q.Nombre.trim()&&q.Nombre.length<=500&&!/[\x00-\x1f]/.test(q.Nombre),'Catalogo: mision');names.set(q.Id,q.Nombre);}
  return {names,date:doc.CapturadoUTC,hash:m[3]};
}
function t16Resolve_(cats,mode,id){
  const own=mode==='Regular'?'regular':'pvp-season', c=cats.get(own);
  if(c&&c.names.has(id))return [c.names.get(id),'Catalogo propio',own,c.date,c.hash];
  const refs=[...cats].filter(([k,v])=>k!==own&&v.names.has(id)).sort((a,b)=>a[0].localeCompare(b[0]));
  if(!refs.length)return ['','ID sin catalogo; tipo no verificado','','',''];
  const name=refs[0][1].names.get(id);
  if(refs.some(([k,v])=>v.names.get(id)!==name))return ['','Referencias en conflicto',refs.map(x=>x[0]).join('/'),'',''];
  return [name,'Referencia de otro modo',refs.map(x=>x[0]).join('/'),refs.map(x=>x[1].date).join(' / '),refs.map(x=>x[1].hash).join(' / ')];
}
function t16Projection_(events,cats){
  const keys=new Map();for(const r of events.values()){const k=r[2]+'|'+r[3];if(!keys.has(k))keys.set(k,[r[2],r[3]]);}
  return [...keys.keys()].sort().map(k=>{const [mode,id]=keys.get(k);return [mode,id,...t16Resolve_(cats,mode,id)];});
}
function t16Names_(ss,folder,events){
  // Latest per mode selected by declared UTC in filename; conflicting same-time versions fail closed.
  const files=folder.getFiles(),latest=new Map();
  while(files.hasNext()){
    const f=files.next(),m=T16_FILE.exec(f.getName());if(!m)continue;
    const old=latest.get(m[1]);
    if(!old||m[2]>old.m[2])latest.set(m[1],{m,f,conflict:false});
    else if(m[2]===old.m[2]&&m[3]!==old.m[3])old.conflict=true;
  }
  const cats=new Map();
  for(const [mode,x] of latest){t2Check_(!x.conflict&&x.f.getSize()<=8*1024*1024,'Catalogo ambiguo o grande: '+mode);const blob=x.f.getBlob();t2Check_(t2Digest_(blob.getBytes())===x.m[3],'Catalogo SHA256');cats.set(mode,t16Catalog_(JSON.parse(blob.getDataAsString('UTF-8')),x.m));}
  if(!cats.size){console.log('T16 nombres: esperando catalogos.');return;}
  let sh=ss.getSheetByName('T2_Nombres');
  if(!sh){sh=ss.insertSheet('T2_Nombres');sh.getRange(1,1,1,T16_HEADERS.length).setValues([T16_HEADERS]).setFontWeight('bold');sh.setFrozenRows(1);}
  t2Check_(sh.getLastColumn()===T16_HEADERS.length&&JSON.stringify(sh.getRange(1,1,1,T16_HEADERS.length).getDisplayValues()[0])===JSON.stringify(T16_HEADERS),'T2_Nombres: cabecera incompatible');
  const rows=t16Projection_(events,cats), old=sh.getLastRow()>1?sh.getRange(2,1,sh.getLastRow()-1,T16_HEADERS.length).getDisplayValues():[];
  // Do not erase an existing projection if a previously synchronized mode has vanished.
  for(const row of old){for(const mode of row[4].split('/').filter(Boolean))t2Check_(cats.has(mode),'Catalogo previo ausente; conservar vista.');}
  if(JSON.stringify(old)!==JSON.stringify(rows)){
    t2Check_(rows.length>=old.length,'Proyeccion menor que anterior; conservar vista.');
    if(rows.length+1>sh.getMaxRows())sh.insertRowsAfter(sh.getMaxRows(),rows.length+1-sh.getMaxRows());
    // Force text, including names beginning with '=' (formula injection guard).
    if(rows.length){const r=sh.getRange(2,1,rows.length,T16_HEADERS.length);r.setNumberFormat('@');r.setValues(rows.map(row=>row.map(v=>/^[=+\-@']/.test(v)?"'"+v:v)));SpreadsheetApp.flush();t2Check_(JSON.stringify(r.getDisplayValues())===JSON.stringify(rows),'Nombres: lectura no coincide');}
  }
  console.log('T16 nombres: '+rows.filter(r=>r[2]).length+'/'+rows.length+' pares modo/ID | catalogos='+cats.size+' | referencia actual, no estado de mision.');
}
function t16ReceiptDoc_(receipt){return {Esquema:1,Tipo:'Tarkoide recibo Sheets',SnapshotSHA256:receipt[0],CoreSHA256:receipt[1],RegistroSHA256:receipt[2],TotalEventos:Number(receipt[3]),ImportadoUTC:receipt[6]};}
function t16Receipts_(folder,events,routes,done){
  // Repair missing receipts for older imports as well; only after rechecking snapshot and durable rows.
  let issued=0;for(const [hash,receipt] of done){
    if(issued>=10)break;
    try {
    const name='tarkoide2-recibo-'+hash+'.json', expected=t16ReceiptDoc_(receipt);
    const existing=folder.getFilesByName(name);
    if(existing.hasNext()){const f=existing.next();t2Check_(!existing.hasNext()&&f.getSize()<=4096&&JSON.stringify(JSON.parse(f.getBlob().getDataAsString('UTF-8')))===JSON.stringify(expected),'Recibo existente incompatible; no sobrescribir');continue;}
    const files=folder.getFilesByName('tarkoide2-seguimiento-'+hash+'.json');if(!files.hasNext())continue;
    const f=files.next();t2Check_(f.getSize()<=25*1024*1024,'Snapshot grande');const blob=f.getBlob();t2Check_(t2Digest_(blob.getBytes())===hash,'Snapshot SHA256 para recibo');
    const doc=t2Validate_(JSON.parse(blob.getDataAsString('UTF-8'))), plan=t2Plan_(doc,hash,receipt[6],events,routes);
    t2Check_(!plan.newEvents.length&&!plan.newRoutes.length&&doc.CoreSHA256===receipt[1]&&doc.RegistroSHA256===receipt[2]&&String(doc.TotalEventos)===receipt[3],'Recibo: evidencia o rutas incompletas');
    folder.createFile(name,JSON.stringify(expected),MimeType.PLAIN_TEXT);issued++;
    } catch(e) { console.warn('T16 recibo pendiente '+hash.substring(0,12)+': '+e.message); }
  }
  console.log('T16 recibos nuevos='+issued);
}
function t16Autopruebas(){
  const id='a'.repeat(24), other='b'.repeat(24), unknown='c'.repeat(24), hash='d'.repeat(64), date='2026-12-06T12:00:00.000Z';
  const doc={Esquema:1,Modo:'regular',Fuente:'https://json.tarkov.dev',CapturadoUTC:date,Misiones:[{Id:id,Nombre:'Regular A'},{Id:other,Nombre:'Shared B'}]};
  const cats=new Map([['regular',t16Catalog_(doc,['','regular','20261206T120000000Z',hash])],['pvp-season',{names:new Map([[id,'Season A']]),date,hash}]]);
  t2Check_(t16Resolve_(cats,'PvpSeason',id)[0]==='Season A','Prueba modo propio');
  t2Check_(t16Resolve_(cats,'PvpSeason',other)[1]==='Referencia de otro modo','Prueba referencia');
  t2Check_(t16Resolve_(cats,'Regular',unknown)[0]==='','Prueba desconocido');
  cats.set('pve',{names:new Map([[other,'Different B']]),date,hash});t2Check_(t16Resolve_(cats,'PvpSeason',other)[1]==='Referencias en conflicto','Prueba conflicto');
  let rejected=false;try{t16Catalog_({...doc,Misiones:[doc.Misiones[0],doc.Misiones[0]]},['','regular','20261206T120000000Z',hash]);}catch(e){rejected=true;}t2Check_(rejected,'Prueba duplicados');
  const events=new Map([['one',['one','p','Regular',id]],['two',['two','p','Regular',id]],['three',['three','q','PvpSeason',id]]]);t2Check_(t16Projection_(events,cats).length===2,'Prueba separacion modo y deduplicacion');
  t2Check_(t16ReceiptDoc_([hash,hash,hash,'475','3','3',date]).TotalEventos===475,'Prueba recibo');
  console.log('T16 autopruebas: 7/7 correctas, sin acceso a Google.');
}
