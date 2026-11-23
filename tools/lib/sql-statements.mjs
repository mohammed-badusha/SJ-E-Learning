// Split PostgreSQL scripts without interpreting/executing their SQL. In
// particular, transaction words and semicolons inside function bodies survive.
export function sqlStatements(source) {
  const result=[];
  let start=0,index=0,state='',tag='',depth=0,escaped=false;
  while(index<source.length) {
    const char=source[index],next=source[index+1];
    if(state==='line') {if(char==='\n') state=''; index++; continue;}
    if(state==='block') {
      if(char==='/'&&next==='*') {depth++;index+=2;}
      else if(char==='*'&&next==='/') {if(--depth===0) state='';index+=2;}
      else index++;
      continue;
    }
    if(state==='single'||state==='double') {
      const quote=state==='single'?"'":'"';
      if(state==='single'&&escaped&&char==='\\') {index+=2;continue;}
      if(char===quote) {if(next===quote) index+=2;else {state='';index++;}}
      else index++;
      continue;
    }
    if(state==='dollar') {
      if(source.startsWith(tag,index)) {index+=tag.length;state='';}
      else index++;
      continue;
    }
    if(char==='-'&&next==='-') {state='line';index+=2;continue;}
    if(char==='/'&&next==='*') {state='block';depth=1;index+=2;continue;}
    if(char==="'"||char==='"') {
      escaped=char==="'"&&/[eE]/.test(source[index-1]||'')&&!/[a-zA-Z_0-9$]/.test(source[index-2]||'');
      state=char==="'"?'single':'double';index++;continue;
    }
    if(char==='$') {
      const match=source.slice(index).match(/^\$(?:[a-zA-Z_][a-zA-Z_0-9]*)?\$/);
      if(match) {tag=match[0];state='dollar';index+=tag.length;continue;}
    }
    if(char===';') {result.push(source.slice(start,index+1));start=index+1;}
    index++;
  }
  if(state&&state!=='line') throw new Error(`Unterminated SQL ${state}`);
  if(source.slice(start).trim()) result.push(source.slice(start));
  return result;
}

export function leadingSql(statement) {
  let index=0;
  while(index<statement.length) {
    if(/\s/.test(statement[index])) {index++;continue;}
    if(statement.startsWith('--',index)) {const end=statement.indexOf('\n',index);index=end<0?statement.length:end+1;continue;}
    if(statement.startsWith('/*',index)) {
      let depth=1;index+=2;
      while(index<statement.length&&depth) {
        if(statement.startsWith('/*',index)) {depth++;index+=2;}
        else if(statement.startsWith('*/',index)) {depth--;index+=2;}
        else index++;
      }
      if(depth) throw new Error('Unterminated leading SQL comment');
      continue;
    }
    break;
  }
  return statement.slice(index).trim();
}

export function withoutTransactions(source) {
  return sqlStatements(source).filter(statement=>{
    const sql=leadingSql(statement);
    if(/^(?:(?:begin|commit|end)(?:\s+(?:work|transaction))?|start\s+transaction)\s*;$/i.test(sql)) return false;
    if(/^(?:begin|commit|end|rollback|abort|start\s+transaction|prepare\s+transaction)\b/i.test(sql))
      throw new Error('Unsupported transaction control in atomic fresh baseline');
    return true;
  }).join('\n');
}
