/** Tarkoide - consolidacion de progreso PvP Regular. */
function actualizarProgresoConsolidado() {
  const ss = SpreadsheetApp.getActiveSpreadsheet();
  function leer(nombre, cabecera) {
    const hoja = ss.getSheetByName(nombre);
    if (!hoja) throw new Error('Falta la hoja: ' + nombre);
    const datos = hoja.getDataRange().getDisplayValues();
    if (datos[0].slice(0, cabecera.length).join('|') !== cabecera.join('|')) {
      throw new Error('Cabecera inesperada en ' + nombre);
    }
    return datos.slice(1).filter(f => f[0]);
  }

  const catalogo = leer('Misiones', ['ID','Misión','Comerciante','Mapas','Nivel mínimo','Experiencia','Kappa','Objetivos','Wiki','Estado registrado']);
  const eventos = leer('Eventos', ['Clave','ID','Misión','Comerciante','Mapa','Evento','Fecha','Sesión']);
  const manual = leer('ProgresoInicial', ['ID','Misión','Comerciante','Mapa en el juego','Estado observado','Progreso observado','Fecha de observación','Fuente']);
  const resultado = consolidarDatosTarkoide_(catalogo, eventos, manual);
  const filas = resultado.filas;
  const hoja = ss.getSheetByName('ProgresoConsolidado') || ss.insertSheet('ProgresoConsolidado');
  if (hoja.getMaxRows() < filas.length) hoja.insertRowsAfter(hoja.getMaxRows(), filas.length - hoja.getMaxRows());
  if (hoja.getMaxColumns() < filas[0].length) hoja.insertColumnsAfter(hoja.getMaxColumns(), filas[0].length - hoja.getMaxColumns());
  const antiguas = hoja.getLastRow();
  hoja.getRange(1, 1, filas.length, filas[0].length).setValues(filas);
  if (antiguas > filas.length) hoja.getRange(filas.length + 1, 1, antiguas - filas.length, filas[0].length).clearContent();
  hoja.setFrozenRows(1);
  hoja.getRange(1, 1, 1, filas[0].length).setBackground('#292D25').setFontColor('#FFFFFF').setFontWeight('bold');
  hoja.getRange(2, 6, Math.max(1, filas.length - 1), 1).setNumberFormat('0%');
  hoja.getRange(2, 7, Math.max(1, filas.length - 1), 1).setNumberFormat('@');
  hoja.getRange(2, 9, Math.max(1, filas.length - 1), 1).setNumberFormat('@');
  [240,260,120,290,155,135,150,140,185,150,135,420].forEach((w,i) => hoja.setColumnWidth(i+1,w));
  SpreadsheetApp.flush();
  console.log('Misiones consolidadas: ' + (filas.length - 1));
  console.log('Resumen: ' + JSON.stringify(resultado.conteos));
  console.log('IDs de eventos fuera del catálogo: ' + resultado.sinCatalogo);
}

function consolidarDatosTarkoide_(catalogo, eventos, manual) {
  const ids = new Set(catalogo.map(f => f[0]));
  const ultimos = new Map();
  const observaciones = new Map();
  const sinCatalogo = new Set();
  const estadosEvento = {'10':'Aceptada','11':'Fallida','12':'Completada'};

  function dia(valor) {
    const s = String(valor || '').trim();
    const iso = s.match(/^(\d{4}-\d{2}-\d{2})/);
    if (iso) return iso[1];
    const local = s.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})/);
    if (local) return local[3]+'-'+local[2].padStart(2,'0')+'-'+local[1].padStart(2,'0');
    return '';
  }

  for (const f of eventos) {
    const p = f[0].split('|');
    const id = f[1];
    if (!ids.has(id)) { sinCatalogo.add(id); continue; }
    if (!estadosEvento[p[1]] || p[0] !== id || !dia(p[2])) continue;
    const e = {estado:estadosEvento[p[1]], fecha:p[2], orden:Number(p[5]) || 0, clave:f[0]};
    const anterior = ultimos.get(id);
    if (!anterior || e.fecha > anterior.fecha || (e.fecha === anterior.fecha && (e.orden > anterior.orden || (e.orden === anterior.orden && e.clave > anterior.clave)))) ultimos.set(id,e);
  }

  for (const f of manual) {
    const fecha = dia(f[6]);
    if (!fecha || !ids.has(f[0]) || !['Activa confirmada','Completada','Fallida'].includes(f[4])) continue;
    const anterior = observaciones.get(f[0]);
    if (!anterior || fecha >= anterior.fecha) {
      const s = String(f[5] || '').trim();
      const n = /^\d+(?:[.,]\d+)?\s*%$/.test(s) ? Number(s.replace('%','').replace(',','.'))/100 : NaN;
      observaciones.set(f[0], {estado:f[4], fecha:fecha, progreso:Number.isFinite(n) && n>=0 && n<=1 ? n : '', fuente:f[7] || 'Observación manual'});
    }
  }

  const filas = [['ID','Misión','Comerciante','Mapas','Estado consolidado','Progreso conocido','Fecha de observación','Último evento','Fecha del evento','Estado Tracker','Fuente del estado','Notas']];
  const conteos = {};
  for (const f of catalogo) {
    const e = ultimos.get(f[0]);
    const m = observaciones.get(f[0]);
    const tracker = f[9];
    const manualVigente = m && (!e || m.fecha >= dia(e.fecha));
    let estado = 'Desconocida', fuente = 'Sin evidencia', progreso = '', notas = [];

    // La finalizacion confirmada por Tracker prevalece sobre una captura antigua.
    if (tracker === 'Completada') {
      estado = 'Completada'; fuente = 'TarkovTracker';
      if (e && e.estado !== 'Completada') notas.push('Tracker y último evento difieren; revisar si hubo reinicio.');
      if (m && m.estado !== 'Completada') notas.push('La captura puede haber quedado desactualizada.');
    } else if (e && e.estado !== 'Aceptada' && (!m || dia(e.fecha) >= m.fecha)) {
      // Si solo sabemos el dia de la captura, un evento terminal del mismo dia prevalece.
      estado = e.estado; fuente = 'Logs';
    } else if (manualVigente) {
      estado = m.estado; fuente = m.fuente;
      if (e && e.estado !== 'Aceptada' && m.fecha > dia(e.fecha)) notas.push('Observación posterior a un evento terminal; revisar si hubo reinicio.');
    } else if (e) {
      estado = e.estado === 'Aceptada' ? 'Activa detectada' : e.estado; fuente = 'Logs';
    }

    if (estado === 'Completada') progreso = 1;
    else if (estado === 'Activa confirmada' && manualVigente) progreso = m.progreso;
    if (estado === 'Activa detectada') notas.push('Aceptación registrada; vigencia actual no verificada.');
    if (estado === 'Desconocida' && tracker === 'Sin completar') notas.push('Sin completar no confirma aceptación.');
    if (m && m.progreso !== '' && estado === 'Activa confirmada') notas.push('Porcentaje de la captura, no en tiempo real.');
    conteos[estado] = (conteos[estado] || 0) + 1;
    filas.push([f[0], f[1], f[2], f[3], estado, progreso, m ? m.fecha : '', e ? e.estado : '', e ? e.fecha : '', tracker, fuente, notas.join(' ')]);
  }
  return {filas:filas, conteos:conteos, sinCatalogo:sinCatalogo.size};
}
