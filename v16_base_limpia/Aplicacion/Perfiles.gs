/** Tarkoide | Perfiles v0.1 — registro y rutas de legado, sin migrar datos.
 * Ejecutar prepararPerfiles una vez; verificarPerfiles es solo lectura.
 * No modifica activadores, tokens, archivos CSV ni tablas preexistentes.
 */
const PF_CABECERA_ = ['Clave interna','Modo','Ciclo','Huella perfil juego','Estado','Espacio','Alias','Origen','Creado UTC'];
const PF_PERSONALES_ = {
  Profile:'Parámetro', Misiones:'ID', Eventos:'Clave', Activas:'ID',
  ProgresoInicial:'ID', HistoriaInicial:'Capítulo', ProgresoConsolidado:'ID',
  Tasks:'ID', Objectives:'ID', Traders:'ID', Hideout:'ID', HideoutParts:'ID',
  ObjetivosDetallados:'ID mision', Sync:'Parámetro'
};
const PF_CATALOGOS_ = ['CatalogoMisiones','CatalogoObjetivos','ObjetivosDatosLargos'];

function prepararPerfiles() {
  const ss = SpreadsheetApp.getActiveSpreadsheet();
  if (!ss) throw new Error('Abrir el Apps Script vinculado a Tarkoide.');
  const lock = LockService.getScriptLock();
  lock.waitLock(30000);
  try {
    pf_validarLegado_(ss);
    let hoja = ss.getSheetByName('Perfiles');
    if (hoja) {
      // Nunca reemplazar ni reparar automaticamente un registro existente.
      pf_leerRegistro_(ss);
      console.log('Perfiles ya existe; no se modificó.');
    } else {
      const alias = pf_aliasLegado_(ss);
      const ahora = new Date().toISOString();
      const filas = [PF_CABECERA_,
        ['p-' + Utilities.getUuid(), 'Regular', 'Legado sin verificar', '',
          'Legado', 'LEGADO', alias, 'Datos existentes; identidad de juego pendiente de vincular', ahora],
        ['', 'PvpSeason', '', '', 'Pendiente', '', '', 'Sin importar; requiere identidad y ciclo', ahora]
      ];
      // El nuevo registro no altera ni copia las tablas personales existentes.
      hoja = ss.insertSheet('Perfiles');
      const rango = hoja.getRange(1,1,filas.length,PF_CABECERA_.length);
      rango.setNumberFormat('@');
      // Evitar interpretar un alias externo como fórmula.
      rango.setValues(filas.map(f => f.map(v => /^[=+\-@]/.test(v) ? "'"+v : v)));
      hoja.setFrozenRows(1);
      hoja.getRange(1,1,1,PF_CABECERA_.length).setBackground('#292D25').setFontColor('#FFFFFF').setFontWeight('bold');
      [315,125,180,240,120,120,190,440,220].forEach((w,i) => hoja.setColumnWidth(i+1,w));
      hoja.getRange(2,8,2,1).setWrap(true);
      SpreadsheetApp.flush();
      console.log('Registro Perfiles creado.');
    }
    pf_informe_(ss);
  } finally { lock.releaseLock(); }
}

function verificarPerfiles() {
  const ss = SpreadsheetApp.getActiveSpreadsheet();
  pf_informe_(ss);
}

function pf_aliasLegado_(ss) {
  const filas = ss.getSheetByName('Profile').getDataRange().getDisplayValues();
  const r = filas.find(f => f[0] === 'Personaje');
  return r ? String(r[1] || '').trim() : '';
}

function pf_validarLegado_(ss) {
  for (const nombre of Object.keys(PF_PERSONALES_)) {
    const h = ss.getSheetByName(nombre);
    if (!h || h.getRange(1,1).getDisplayValue() !== PF_PERSONALES_[nombre]) {
      throw new Error('Tabla de legado ausente o cabecera inesperada: ' + nombre);
    }
  }
  for (const nombre of PF_CATALOGOS_) {
    const h = ss.getSheetByName(nombre);
    if (!h || h.getLastRow() < 1) throw new Error('Falta catálogo: ' + nombre);
  }
}

function pf_leerRegistro_(ss) {
  const h = ss.getSheetByName('Perfiles');
  if (!h) throw new Error('Ejecutar prepararPerfiles primero.');
  const filas = h.getDataRange().getDisplayValues();
  if (filas[0].slice(0,PF_CABECERA_.length).join('|') !== PF_CABECERA_.join('|')) {
    throw new Error('Cabecera inesperada en Perfiles. No se modificó el registro.');
  }
  const registros = filas.slice(1).filter(f => f.some(v => v !== '')).map(f => ({
    clave:f[0], modo:f[1], ciclo:f[2], huella:f[3], estado:f[4], espacio:f[5]
  }));
  const legado = registros.filter(r => r.estado === 'Legado');
  const pendientes = registros.filter(r => r.estado === 'Pendiente');
  // En v0.1 solo está habilitado el legado; cualquier otro registro requiere migración.
  if (legado.length !== 1 || legado[0].modo !== 'Regular' || legado[0].espacio !== 'LEGADO' ||
      !/^p-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(legado[0].clave) ||
      legado[0].huella !== '' || legado[0].ciclo !== 'Legado sin verificar' ||
      pendientes.length !== 1 || pendientes[0].modo !== 'PvpSeason' ||
      pendientes[0].clave !== '' || pendientes[0].ciclo !== '' || pendientes[0].huella !== '' || pendientes[0].espacio !== '' ||
      registros.length !== 2) {
    throw new Error('Registro no compatible con Perfiles v0.1; no se habilitarán rutas.');
  }
  return {legado:legado[0], seasonal:pendientes[0]};
}

// Resolución explícita para futuras funciones. No es un selector automático.
// Una clave vacía, Seasonal o desconocida jamás utiliza las tablas de legado.
function pf_resolverHojaPersonal_(ss, clave, tabla) {
  if (!Object.prototype.hasOwnProperty.call(PF_PERSONALES_,tabla)) throw new Error('Tabla personal no autorizada: ' + tabla);
  const r = pf_leerRegistro_(ss);
  if (!clave || clave !== r.legado.clave) throw new Error('Perfil no habilitado. No se permiten rutas de respaldo.');
  const h = ss.getSheetByName(tabla);
  if (!h || h.getRange(1,1).getDisplayValue() !== PF_PERSONALES_[tabla]) throw new Error('Ruta de legado inválida: ' + tabla);
  return h;
}

function pf_informe_(ss) {
  pf_validarLegado_(ss);
  const r = pf_leerRegistro_(ss);
  const contar = tabla => Math.max(0,pf_resolverHojaPersonal_(ss,r.legado.clave,tabla).getLastRow()-1);
  const eventos = contar('Eventos');
  const inicial = contar('ProgresoInicial');
  const historia = contar('HistoriaInicial');
  const misiones = contar('ProgresoConsolidado');
  const objetivos = contar('ObjetivosDetallados');
  // Comprobar que las claves ajenas no obtienen acceso a la ruta de legado.
  for (const clave of ['', 'PvpSeason', 'perfil-desconocido']) {
    let rechazada = false;
    try { pf_resolverHojaPersonal_(ss,clave,'Eventos'); } catch(e) { rechazada = true; }
    if (!rechazada) throw new Error('Fallo de aislamiento de rutas.');
  }
  console.log('PvP Regular: legado registrado; vinculación de identidad pendiente.');
  console.log('PvP Seasonal: pendiente; sin ruta de importación.');
  console.log('Eventos de legado: ' + eventos);
  console.log('Observaciones iniciales: ' + inicial);
  console.log('Objetivos de historia: ' + historia);
  console.log('Misiones consolidadas: ' + misiones);
  console.log('Objetivos detallados: ' + objetivos);
  console.log('Rutas ajenas al legado: rechazadas (3/3).');
  console.log('Perfiles v0.1: correcto. Sin cambios en sincronización existente.');
}
