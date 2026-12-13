// Tarkoide - Modulo de objetivos v0.3 (PvP Regular)
// Solo lee fuentes de datos; no modifica TarkovTracker ni el juego.
function importarCatalogoObjetivos() {
  const lock = LockService.getScriptLock();
  lock.waitLock(30000);
  try {
    const ss = SpreadsheetApp.getActiveSpreadsheet();
    const base = 'https://json.tarkov.dev/regular/';
    const rutas = ['tasks', 'tasks_en', 'maps'];
    // Leer cada endpoint por separado para identificar respuestas inesperadas.
    const datos = rutas.map(ruta => {
      const r = UrlFetchApp.fetch(base + ruta, {
        method: 'get', muteHttpExceptions: true,
        headers: { Accept: 'application/json' }
      });
      const codigo = r.getResponseCode();
      if (codigo !== 200) throw new Error(ruta + ': HTTP ' + codigo);
      let json;
      try { json = JSON.parse(r.getContentText()); }
      catch (e) { throw new Error(ruta + ': HTTP 200 pero no contiene JSON valido'); }
      console.log(ruta + ': HTTP ' + codigo + ' | ' + to_formato(json));
      return json;
    });
    const catalogo = to_construirCatalogo(
      to_leer(ss, 'CatalogoMisiones', 'ID'), datos[0], datos[1], datos[2]
    );
    // Preparar referencias antes de escribir; no truncar los datos de la API.
    const largos = to_separarDatosLargos(catalogo.filas);
    console.log('Campos largos derivados: ' + largos.campos + ' | Valores distintos: ' + largos.valores + ' | Fragmentos: ' + (largos.filas.length - 1));
    console.log('Campos afectados: ' + (largos.detalle.join(', ') || 'ninguno'));
    to_escribir(ss, 'ObjetivosDatosLargos', largos.filas);
    to_escribir(ss, 'CatalogoObjetivos', largos.catalogo);
    console.log('Misiones con objetivos: ' + catalogo.misiones);
    console.log('Objetivos del catalogo: ' + (catalogo.filas.length - 1));
    console.log('Misiones sin correspondencia o sin objetivos: ' + catalogo.faltantes.join(', '));
    console.log('Descripciones sin traducir: ' + catalogo.sinTraduccion);
    actualizarObjetivosTarkov();
    SpreadsheetApp.flush();
  } finally {
    lock.releaseLock();
  }
}

// Esta funcion solo cruza las tablas locales. Se puede integrar luego al ciclo de 5 min.
function actualizarObjetivosTarkov() {
  const ss = SpreadsheetApp.getActiveSpreadsheet();
  const cat = to_leer(ss, 'CatalogoObjetivos', 'ID mision');
  const progreso = to_leer(ss, 'ProgresoConsolidado', 'ID');
  const registro = to_leer(ss, 'Objectives', 'ID');
  const resultado = to_cruzarObjetivos(cat, progreso, registro);
  to_escribir(ss, 'ObjetivosDetallados', resultado.filas);
  console.log('Objetivos cruzados: ' + (resultado.filas.length - 1));
  console.log('Objetivos con registro Tracker: ' + resultado.conRegistro);
  console.log('Objetivos de misiones activas con registro Tracker: ' + resultado.activosConRegistro);
  console.log('IDs de Tracker fuera del catalogo: ' + resultado.fueraCatalogo);
}

function to_leer(ss, nombre, encabezado) {
  const hoja = ss.getSheetByName(nombre);
  if (!hoja) throw new Error('Falta la hoja ' + nombre);
  const filas = hoja.getDataRange().getValues();
  if (filas[0][0] !== encabezado) throw new Error('Encabezado inesperado en ' + nombre);
  return filas;
}

// Diagnostico: no imprime datos personales, tokens ni respuestas completas.
function to_formato(x) {
  if (x === null) return 'null';
  if (Array.isArray(x)) return 'array (' + x.length + ')';
  if (typeof x !== 'object') return typeof x;
  const k = Object.keys(x);
  return 'objeto (' + k.length + ' claves), primeras: ' + k.slice(0, 6).join(', ');
}

// Aceptar colecciones por ID o arrays, con o sin envoltorio data.
function to_coleccion(json, campo, validar) {
  const base = json && json.data;
  const opciones = [json && json[campo], base && base[campo], base, json];
  for (const x of opciones) {
    if (!x || typeof x !== 'object') continue;
    const filas = Object.values(x);
    if (filas.length && filas.every(validar)) return filas;
  }
  throw new Error(campo + ': coleccion no reconocida. ' + to_formato(json));
}

function to_diccionario(json) {
  const base = json && json.data;
  const opciones = [json, base, json && json.translations, base && base.translations];
  for (const x of opciones) {
    if (!x || typeof x !== 'object' || Array.isArray(x)) continue;
    const pares = Object.entries(x).filter(([k,v]) => /^[a-f0-9]{24}(?:\s.*)?$/i.test(k) && typeof v === 'string');
    if (pares.length) {
      // Conservar tambien claves de traduccion que no son IDs hexadecimales.
      return Object.fromEntries(Object.entries(x).filter(([k,v]) => typeof v === 'string'));
    }
  }
  throw new Error('tasks_en: diccionario no reconocido. ' + to_formato(json));
}

function to_construirCatalogo(catalogo, data, traducciones, dataMapas) {
  const registrosTareas = to_coleccion(data, 'tasks', t => t && typeof t.id === 'string' && Array.isArray(t.objectives));
  const registrosMapas = to_coleccion(dataMapas, 'maps', m => m && typeof m.id === 'string' && typeof m.normalizedName === 'string');
  traducciones = to_diccionario(traducciones);
  const tareas = new Map(registrosTareas.map(t => [String(t.id), t]));
  const mapas = new Map(registrosMapas.map(m => [String(m.id), m.normalizedName || m.id]));
  console.log('Tareas recibidas: ' + tareas.size + ' | Mapas: ' + mapas.size + ' | Traducciones: ' + Object.keys(traducciones).length);
  const filas = [[
    'ID mision', 'Mision', 'Comerciante', 'ID objetivo', 'Descripcion (EN)',
    'Tipo', 'Mapas del objetivo', 'Opcional', 'Cantidad requerida',
    'Found in Raid', 'IDs de items', 'ID quest item', 'Llaves de la mision (JSON)',
    'Restricciones (JSON)', 'Zonas (IDs)', 'Wiki'
  ]];
  let misiones = 0, sinTraduccion = 0;
  const faltantes = [];
  const vistos = new Set();
  for (const f of catalogo.slice(1)) {
    if (!f[0]) continue;
    const t = tareas.get(String(f[0]));
    if (!t || !Array.isArray(t.objectives) || !t.objectives.length) {
      faltantes.push(String(f[0]) + ' ' + f[1]); continue;
    }
    misiones++;
    for (const o of t.objectives) {
      if (!o.id) throw new Error('Objetivo sin ID: ' + t.id);
      const clave = t.id + '|' + o.id;
      if (vistos.has(clave)) throw new Error('Objetivo duplicado: ' + clave);
      vistos.add(clave);
      const desc = traducciones[o.description] || traducciones[o.id];
      if (typeof desc !== 'string' || !desc.trim()) sinTraduccion++;
      const mapIds = [...new Set([...(o.maps || []), ...(o.zones || []).map(z => z.map), ...(o.possibleLocations || []).map(z => z.map)].filter(Boolean))];
      const restricciones = {};
      for (const k of ['usingWeapon','usingWeaponMods','wearing','notWearing','targetNames','bodyParts','shotType','distance','timeFromHour','timeUntilHour','enemyHealthEffect','playerHealthEffect','minDurability','maxDurability','dogTagLevel','exitName','exitStatus','requiredKeys','markerItem','marker','skill','level','count','plantTime','item','zoneNames','extractStatus']) {
        if (o[k] !== undefined && o[k] !== null) restricciones[k] = o[k];
      }
      filas.push([String(t.id), String(f[1]), String(f[2]), String(o.id),
        typeof desc === 'string' && desc.trim() ? desc : 'Sin descripcion traducida',
        o.type || '', mapIds.map(id => mapas.get(String(id)) || id).join(', '),
        o.optional === true ? 'Si' : o.optional === false ? 'No' : '',
        typeof o.count === 'number' ? o.count : '',
        o.foundInRaid === true ? 'Si' : o.foundInRaid === false ? 'No' : '',
        (o.items || []).map(x => typeof x === 'string' ? x : (x.id || JSON.stringify(x))).join(', '),
        o.questItem ? (typeof o.questItem === 'string' ? o.questItem : JSON.stringify(o.questItem)) : '',
        JSON.stringify(t.neededKeys || []), JSON.stringify(restricciones),
        (o.zones || []).map(z => z.id || '').filter(Boolean).join(', '), t.wikiLink || f[8] || ''
      ]);
    }
  }
  if (!misiones || filas.length < 2) throw new Error('No se recuperaron objetivos validos');
  return {filas, misiones, faltantes, sinTraduccion};
}

function to_cruzarObjetivos(cat, progreso, registro) {
  const estados = new Map(progreso.slice(1).filter(f => f[0]).map(f => [String(f[0]), f[4]]));
  const personal = new Map();
  for (const f of registro.slice(1)) {
    if (!f[0]) continue;
    const obj = JSON.parse(String(f[1]));
    if (String(obj.id) !== String(f[0])) throw new Error('ID personal inconsistente: ' + f[0]);
    personal.set(String(f[0]), obj);
  }
  const filas = [[...cat[0], 'Estado mision', 'Estado objetivo (Tracker)', 'Cantidad registrada (Tracker)']];
  const ids = new Set();
  let conRegistro = 0, activosConRegistro = 0;
  for (const f of cat.slice(1)) {
    if (!f[0]) continue;
    const estado = estados.get(String(f[0])) || 'Desconocida';
    const p = personal.get(String(f[3]));
    ids.add(String(f[3]));
    if (p) {
      conRegistro++;
      if (estado === 'Activa confirmada' || estado === 'Activa detectada') activosConRegistro++;
    }
    filas.push([...f, estado,
      p?.complete === true ? 'Completado registrado' : p?.complete === false ? 'No completado registrado' : 'Sin registro',
      typeof p?.count === 'number' ? p.count : ''
    ]);
  }
  return {filas, conRegistro, activosConRegistro, fueraCatalogo:[...personal.keys()].filter(id => !ids.has(id)).length};
}

// Google Sheets limita la longitud de cada celda. Guardar textos largos
// completos en fragmentos de 20.000 caracteres (UTF-16), sin perder contenido.
// La misma referencia se conserva al cruzar el catalogo con el progreso.
function to_separarDatosLargos(filas) {
  const extra = [['Referencia', 'ID mision (primera aparicion)', 'ID objetivo (primera aparicion)', 'Campo (primera aparicion)', 'Parte', 'Total partes', 'Texto (prefijo TXT:)']];
  const vistos = new Map();
  const camposPorNombre = new Map();
  let campos = 0;
  const catalogo = filas.map((f, i) => f.map((v, j) => {
    if (i === 0 || typeof v !== 'string' || v.length <= 49000) return v;
    campos++;
    const campo = String(filas[0][j]);
    camposPorNombre.set(campo, (camposPorNombre.get(campo) || 0) + 1);
    // Evitar repetir, por ejemplo, las mismas llaves en varios objetivos.
    if (vistos.has(v)) return vistos.get(v);
    const ref = '@ObjetivosDatosLargos:DL' + String(vistos.size + 1).padStart(6, '0');
    vistos.set(v, ref);
    const partes = [];
    for (let inicio = 0; inicio < v.length;) {
      let fin = Math.min(inicio + 20000, v.length);
      // No dividir un par sustituto (por ejemplo, un emoji).
      if (fin < v.length && /[\uD800-\uDBFF]/.test(v.charAt(fin - 1))) fin--;
      partes.push(v.slice(inicio, fin));
      inicio = fin;
    }
    partes.forEach((parte, k) => extra.push([ref, String(f[0]), String(f[3]), campo, k + 1, partes.length, 'TXT:' + parte]));
    if (vistos.size <= 10) console.log('Campo largo: ' + f[1] + ' | ' + f[3] + ' | ' + campo + ' | ' + v.length + ' caracteres');
    return ref;
  }));
  return {catalogo, filas: extra, campos, valores: vistos.size, detalle: [...camposPorNombre].map(([k,v]) => k + ': ' + v)};
}

// Utilidad para futuros modulos: pasar las filas de ObjetivosDatosLargos
// y recuperar exactamente el valor original antes de interpretar su JSON.
function to_resolverDatoLargo(valor, filasLargas) {
  if (typeof valor !== 'string' || !valor.startsWith('@ObjetivosDatosLargos:')) return valor;
  const partes = filasLargas.slice(1).filter(f => f[0] === valor).sort((a,b) => Number(a[4]) - Number(b[4]));
  if (!partes.length || partes.some((f,i) => Number(f[4]) !== i+1 || Number(f[5]) !== partes.length || typeof f[6] !== 'string' || !f[6].startsWith('TXT:'))) {
    throw new Error('Fragmentos incompletos: ' + valor);
  }
  return partes.map(f => f[6].slice(4)).join('');
}

function to_escribir(ss, nombre, filas) {
  const ancho = filas[0].length;
  // No interpretar texto de la API como formulas de Sheets.
  const valores = filas.map((f, i) => f.map((v, j) => {
    if (typeof v === 'string' && v.length > 49000) throw new Error('Celda demasiado larga en ' + nombre + ' fila ' + (i + 1) + ' columna ' + (j + 1) + ' longitud ' + v.length);
    return typeof v === 'string' && v.startsWith('=') ? "'" + v : v;
  }));
  const hoja = ss.getSheetByName(nombre) || ss.insertSheet(nombre);
  const anterior = hoja.getLastRow();
  if (hoja.getMaxRows() < filas.length) hoja.insertRowsAfter(hoja.getMaxRows(), filas.length - hoja.getMaxRows());
  if (hoja.getMaxColumns() < ancho) hoja.insertColumnsAfter(hoja.getMaxColumns(), ancho - hoja.getMaxColumns());
  hoja.getRange(1, 1, filas.length, ancho).setValues(valores);
  if (anterior > filas.length) hoja.getRange(filas.length + 1, 1, anterior - filas.length, ancho).clearContent();
  hoja.setFrozenRows(1);
  hoja.getRange(1, 1, 1, ancho).setBackground('#292D25').setFontColor('#FFFFFF').setFontWeight('bold');
  hoja.setColumnWidths(1, ancho, 160);
  hoja.setColumnWidth(2, 260);
  hoja.setColumnWidth(5, nombre === 'ObjetivosDatosLargos' ? 90 : 420);
  if (nombre === 'ObjetivosDatosLargos') hoja.setColumnWidth(7, 420);
  const filtro = hoja.getFilter();
  if (filtro) filtro.remove();
  hoja.getRange(1, 1, filas.length, ancho).createFilter();
}
