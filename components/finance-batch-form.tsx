'use client';
import {useEffect,useRef,useState,type FormEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Camera,Plus,Trash2,FileImage} from 'lucide-react';
import {money,errorText} from '@/lib/finance-types';
type Line={contributor_id:string;fund:'fijo'|'secundario';date:string;period:string;amount:string;note:string};
type Person={id:string;name:string};
const today=()=>new Intl.DateTimeFormat('en-CA',{timeZone:'America/Lima',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date());
function fresh(id:string):Line{const d=today();return {contributor_id:id,fund:'fijo',date:d,period:d.slice(0,7)+(Number(d.slice(8))<=15?'-01':'-16'),amount:'',note:''}}
const mime:Record<string,string>={'image/jpeg':'jpg','image/png':'png','image/webp':'webp','application/pdf':'pdf'};
export default function FinanceBatchForm({sb,spaceId,userId,people,onClose,onSaved}:{sb:SupabaseClient;spaceId:string;userId:string;people:Person[];onClose:()=>void;onSaved:()=>void}){
 const [lines,setLines]=useState<Line[]>([fresh(userId)]),[files,setFiles]=useState<File[]>([]),[previews,setPreviews]=useState<string[]>([]),[busy,setBusy]=useState(false),[error,setError]=useState(''),[locked,setLocked]=useState(false);
 const batch=useRef<string>(''),uploaded=useRef<Map<string,string>>(new Map()),submitting=useRef(false);
 useEffect(()=>{const urls=files.map(f=>f.type.startsWith('image/')?URL.createObjectURL(f):'');setPreviews(urls);return()=>urls.forEach(u=>{if(u)URL.revokeObjectURL(u)})},[files]);
 const total=lines.reduce((n,l)=>n+(Number(l.amount)||0),0);
 const update=(i:number,patch:Partial<Line>)=>setLines(old=>old.map((l,j)=>j===i?{...l,...patch}:l));
 function addFiles(input:FileList|null){if(!input)return;const selected=Array.from(input);if(selected.some(f=>!mime[f.type]||f.size>5242880||!f.size)){setError('Usa JPG, PNG, WEBP o PDF de hasta 5 MB por archivo.');return}
 const all=[...files];for(const f of selected)if(!all.some(x=>x.name===f.name&&x.size===f.size&&x.lastModified===f.lastModified))all.push(f);if(all.length>5){setError('Puedes adjuntar hasta cinco comprobantes.');return}setFiles(all);setError('')}
 async function submit(e:FormEvent){e.preventDefault();if(submitting.current)return;submitting.current=true;setBusy(true);setError('');
 try{if(!lines.length||lines.some(l=>!people.some(p=>p.id===l.contributor_id)||!l.date||!l.period||!Number.isFinite(Number(l.amount))||Number(l.amount)<=0||Number(l.amount)>999999999||Math.abs(Number(l.amount)*100-Math.round(Number(l.amount)*100))>0.00001))throw new Error('Revisa los integrantes, fechas e importes.');
 const payload=lines.map(l=>({contributor_id:l.contributor_id,fund:l.fund,date:l.date,from:l.period,to:l.period,amount:Number(l.amount),allocations:[{date:l.period,amount:Number(l.amount)}],note:l.note}));
 if(!batch.current)batch.current=crypto.randomUUID();setLocked(true);
 const attachments=[];for(let i=0;i<files.length;i++){const f=files[i],path=spaceId+'/'+userId+'/'+batch.current+'/'+i+'.'+mime[f.type];if(!uploaded.current.has(path)){const {error:err}=await sb.storage.from('mi-espacio-aportes').upload(path,f,{upsert:false,contentType:f.type});if(err)throw err;uploaded.current.set(path,path)}attachments.push({path,name:f.name.slice(0,255)})}
 const {error:err}=await sb.rpc('finance_add_batch',{p_space:spaceId,p_batch:batch.current,p_lines:payload,p_files:attachments});if(err)throw err;onSaved();onClose();
 }catch(e){setError(errorText(e))}finally{submitting.current=false;setBusy(false)}}
 return <div className="finance-overlay"><section className="finance-dialog" role="dialog" aria-modal="true" aria-label="Registrar aportes compartidos"><div className="finance-dialog-head"><div><h3>Registrar aportes</h3><p className="finance-hint">Una operación, varios aportantes y comprobantes.</p></div><button type="button" disabled={busy} onClick={onClose} aria-label="Cerrar">×</button></div>
 <form className="finance-form" onSubmit={submit}><fieldset disabled={locked||busy} className="batch-fieldset">
 {lines.map((l,i)=><article key={i} className="batch-line"><div className="batch-line-head"><strong>Aporte {i+1}</strong>{lines.length>1&&<button type="button" className="outline" aria-label={'Quitar aporte '+(i+1)} onClick={()=>setLines(old=>old.filter((_,j)=>j!==i))}><Trash2 size={16}/></button>}</div>
 <div className="finance-form-grid"><label>Quién aportó<select value={l.contributor_id} onChange={e=>update(i,{contributor_id:e.target.value})}>{people.map(p=><option key={p.id} value={p.id}>{p.name}{p.id===userId?' (tú)':''}</option>)}</select></label><label>Fondo<select value={l.fund} onChange={e=>update(i,{fund:e.target.value as Line['fund']})}><option value="fijo">Ahorro fijo</option><option value="secundario">Ahorro secundario</option></select></label><label>Importe (S/)<input type="number" inputMode="decimal" min=".01" max="999999999" step=".01" required value={l.amount} onChange={e=>update(i,{amount:e.target.value})}/></label><label>Fecha real del depósito<input type="date" required value={l.date} onChange={e=>update(i,{date:e.target.value})}/></label><label>Mes del aporte<input type="month" required value={l.period.slice(0,7)} onChange={e=>update(i,{period:e.target.value+'-'+l.period.slice(8)})}/></label><label>Quincena<select value={l.period.slice(8)} onChange={e=>update(i,{period:l.period.slice(0,7)+'-'+e.target.value})}><option value="01">Primera · 1 al 15</option><option value="16">Segunda · 16 a fin de mes</option></select></label></div><label>Nota (opcional)<input maxLength={1200} value={l.note} onChange={e=>update(i,{note:e.target.value})}/></label></article>)}
 <button className="outline" type="button" disabled={lines.length>=30} onClick={()=>setLines(old=>[...old,{...old[old.length-1],contributor_id:people.find(p=>p.id!==old[old.length-1].contributor_id)?.id||userId,amount:''}])}><Plus size={17}/> Agregar otro aporte</button>
 <div className="batch-upload"><Camera size={24}/><strong>Comprobantes compartidos</strong><small>Las imágenes respaldan todos los aportes de esta operación.</small><input type="file" multiple accept="image/jpeg,image/png,image/webp,application/pdf" aria-label="Seleccionar comprobantes" onChange={e=>{addFiles(e.target.files);e.target.value=''}}/><small>Hasta 5 archivos · 5 MB por archivo</small></div>
 {files.map((f,i)=><div className="batch-file" key={i}>{previews[i]?<img src={previews[i]} alt="Vista previa"/>:<FileImage size={24}/>}<span>{f.name}</span><button type="button" className="outline" aria-label="Quitar comprobante" onClick={()=>setFiles(old=>old.filter((_,j)=>j!==i))}>×</button></div>)}</fieldset>
 <div className="batch-total"><span>Total de aportes · {lines.length}</span><strong>{money(total)}</strong></div>
 {error&&<p role="alert" className="finance-error">{error}{locked&&' Si falló la conexión, reintenta el mismo registro para evitar duplicados.'}</p>}
 <div className="finance-form-actions"><button className="outline" type="button" disabled={busy} onClick={onClose}>Cerrar</button><button className="primary" disabled={busy||!people.length}>{busy?'Guardando…':locked?'Reintentar guardado':'Guardar aportes'}</button></div></form></section></div>
}
