'use strict';
(() => {
  const KEY = 'sigman-website-demo-v1';
  const THEME = 'sigman-website-theme-v1';
  const PILOT = 'sigman-website-pilot-draft-v1';
  const $ = (selector, root = document) => root.querySelector(selector);
  const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
  const labels = {todo:'未开始', doing:'进行中', blocked:'受阻', done:'已完成'};
  const escape = value => String(value).replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  let storageAvailable = true;
  function read(key) { try { return localStorage.getItem(key); } catch { storageAvailable = false; return null; } }
  function write(key,value) { try { localStorage.setItem(key,value); return true; } catch { storageAvailable=false; return false; } }
  let toastTimer;
  function announce(message) {
    const activeDialog = $('dialog[open]');
    let target;
    if (activeDialog) {
      target = $('#dialog-feedback', activeDialog);
      if (!target) { target=document.createElement('p'); target.id='dialog-feedback'; target.className='fine-print'; target.setAttribute('role','status'); activeDialog.append(target); }
    } else target = $('#toast');
    if (!target) return;
    target.textContent=message; target.hidden=false;
    if (!activeDialog) { clearTimeout(toastTimer); toastTimer=setTimeout(() => { target.hidden=true; }, 5000); }
  }
  function setTheme(theme, persist=false) {
    document.documentElement.dataset.theme=theme;
    const button=$('#theme-toggle');
    const label=theme==='dark'?'切换浅色外观':'切换深色外观';
    button?.setAttribute('aria-label',label); button?.setAttribute('title',label);
    if (persist) write(THEME,theme);
  }
  const savedTheme=read(THEME);
  setTheme(['dark','light'].includes(savedTheme)?savedTheme:(matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light'));
  $('#theme-toggle')?.addEventListener('click',()=>setTheme(document.documentElement.dataset.theme==='dark'?'light':'dark',true));
  $('.menu-toggle')?.addEventListener('click',e=>{
    const button=e.currentTarget, expanded=button.getAttribute('aria-expanded')==='true';
    button.setAttribute('aria-expanded',String(!expanded)); button.setAttribute('aria-label',expanded?'打开导航':'关闭导航'); $('#mobile-nav').hidden=expanded;
  });
  $$('#mobile-nav a').forEach(a=>a.addEventListener('click',()=>{ $('#mobile-nav').hidden=true; $('.menu-toggle').setAttribute('aria-expanded','false'); }));
  document.addEventListener('keydown',e=>{if(e.key==='Escape'&&!$('#mobile-nav').hidden){$('#mobile-nav').hidden=true;$('.menu-toggle').setAttribute('aria-expanded','false');$('.menu-toggle').focus();}});
  async function copy(text, message='已复制示例说明。') {
    try { if(!navigator.clipboard?.writeText) throw new Error('unavailable'); await navigator.clipboard.writeText(text); announce(message); }
    catch { const dialog=document.createElement('dialog'); dialog.setAttribute('aria-label','手动复制文字'); const heading=document.createElement('h2');heading.textContent='请手动复制';const label=document.createElement('label');label.textContent='浏览器未允许写入剪贴板，可选中以下文字复制。';const area=document.createElement('textarea');area.value=text;area.readOnly=true;area.rows=10;label.append(area);const button=document.createElement('button');button.className='button dark copy-fallback-close';button.textContent='关闭';button.addEventListener('click',()=>dialog.close());dialog.append(heading,label,button);document.body.append(dialog);dialog.addEventListener('close',()=>dialog.remove());dialog.showModal();area.focus();area.select(); }
  }
  $$('.copy-code').forEach(button=>button.addEventListener('click',()=>copy($('pre',button.parentElement).textContent)));
  $('#clear-site-data')?.addEventListener('click',()=>{try{localStorage.removeItem(KEY);localStorage.removeItem(THEME);localStorage.removeItem(PILOT);setTheme(matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light');announce('已清除本网站的演示记录、外观偏好和意向草稿。');}catch{announce('浏览器未允许清理本地存储，请在浏览器设置中处理此网站的数据。');}});
  const pilotForm = $('#pilot-draft');
  if (pilotForm) {
    const fields = ['role','pain','time','intent','reason'];
    const status = $('#pilot-status');
    function collect() { return Object.fromEntries(fields.map(key=>[key,$('#pilot-'+key).value.trim().slice(0,600)])); }
    function draftText(data) { return `价格研究意向草稿 — 未发送、未登记、未付款
仅保存在本机，不构成报名、购买或付款承诺。
实验报价：¥49 / 单人 30 天，不自动续费；尚未开放购买。
正式试用 1 天 / 测试服务 10 分钟不变，模拟升级不是购买。

角色：${data.role}
真实痛点：${data.pain}
预计项目时间：${data.time||'未填写'}
报价意向：${data.intent}
原因或顾虑：${data.reason||'未填写'}

拟议范围：本地设计范围、预览、PRD、需求版本、进度与变更复核。
不承诺：团队云协作、无限 Figma 配额、完整 AI 自动开发。`; }
    function display(data) { $('#pilot-output').value=draftText(data);$('#pilot-result').hidden=false; }
    try {
      const prior=JSON.parse(read(PILOT)||'null');
      if(prior&&typeof prior==='object'&&!Array.isArray(prior)) {
        fields.forEach(key=>{if(typeof prior[key]==='string')$('#pilot-'+key).value=prior[key].slice(0,600);});
        display(collect());status.textContent='已恢复本机草稿；未发送、未登记、未付款。';
      }
    } catch { status.textContent='本机草稿无法读取，可重新填写；没有发送任何内容。'; }
    $('#pilot-pain').addEventListener('input',()=>$('#pilot-pain').setCustomValidity(''));
    function generate(save=false) {
      $('#pilot-pain').setCustomValidity($('#pilot-pain').value.trim()?'':'请写下你真正想解决的问题，不能只填空格。');
      if(!pilotForm.reportValidity())return null;
      const data=collect();display(data);
      const saved=save&&write(PILOT,JSON.stringify(data));
      status.textContent=saved?'草稿已保存在本浏览器；未发送、未登记、未付款。':save?'浏览器禁止本地保存；草稿仅在当前页面，可复制或下载。未发送、未登记、未付款。':'已按当前填写内容生成草稿；未发送、未登记、未付款。';
      return draftText(data);
    }
    pilotForm.addEventListener('submit',event=>{event.preventDefault();if(generate(true))$('#pilot-output').focus();});
    $('#copy-pilot').addEventListener('click',()=>{const value=generate();if(value)copy(value,'已复制意向草稿；未发送、未登记、未付款。');});
    $('#download-pilot').addEventListener('click',()=>{const value=generate();if(!value)return;const url=URL.createObjectURL(new Blob([value],{type:'text/plain;charset=utf-8'}));const a=document.createElement('a');a.href=url;a.download='layrune-pilot-draft.txt';document.body.append(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);status.textContent='已请求浏览器下载本地草稿；未发送、未登记、未付款。';});
    $('#clear-pilot').addEventListener('click',()=>{try{localStorage.removeItem(PILOT);pilotForm.reset();$('#pilot-pain').setCustomValidity('');$('#pilot-output').value='';$('#pilot-result').hidden=true;status.textContent='已清除本机意向草稿。之前下载或复制的副本需自行管理。';}catch{status.textContent='浏览器未允许清除本地存储；请在浏览器设置中处理本站记录。';}});
  }
  // Native workflow media remains source-less until an explicit play or retry click.
  const workflowVideos = $$('[data-workflow-player] video');
  $$('[data-workflow-player]').forEach(player => {
    const video = $('video', player);
    const playButton = $('[data-video-play]', player);
    const status = $('[data-video-status]', player);
    const error = $('[data-video-error]', player);
    const track = $('track', video);
    const narrow = matchMedia('(max-width: 680px)');
    let loaded = false, failed = false, attempt = 0, focusAfterStart = false;
    const updatePoster = () => {
      if (!loaded) video.poster = narrow.matches ? video.dataset.mobilePoster : video.dataset.desktopPoster;
    };
    updatePoster();
    narrow.addEventListener('change', updatePoster);
    video.tabIndex = -1;
    const fail = () => {
      failed = true;
      status.hidden = true;
      error.hidden = false;
      playButton.hidden = false;
      playButton.disabled = false;
      playButton.textContent = '重试播放';
    };
    playButton.addEventListener('click', () => {
      const token = ++attempt;
      focusAfterStart = true;
      video.controls = true;
      video.tabIndex = 0;
      workflowVideos.forEach(other => { if (other !== video) other.pause(); });
      error.hidden = true;
      status.textContent = '正在加载操作步骤…';
      status.hidden = false;
      playButton.disabled = true;
      if (!loaded || failed) {
        video.src = narrow.matches ? video.dataset.mobileSrc : video.dataset.desktopSrc;
        video.poster = narrow.matches ? video.dataset.mobilePoster : video.dataset.desktopPoster;
        if (track) track.src = track.dataset.src;
        loaded = true;
        failed = false;
        video.load();
      } else if (video.ended) {
        video.currentTime = 0;
      }
      const playing = video.play();
      if (playing) playing.catch(reason => {
        if (token !== attempt) return;
        if (reason.name === 'AbortError') {
          status.hidden = true;
          playButton.disabled = false;
          playButton.hidden = false;
          playButton.textContent = '继续播放';
        } else fail();
      });
    });
    video.addEventListener('playing', () => {
      status.hidden = true;
      error.hidden = true;
      playButton.hidden = true;
      playButton.disabled = false;
      if (focusAfterStart) { video.focus({preventScroll: true}); focusAfterStart = false; }
    });
    video.addEventListener('waiting', () => {
      if (loaded && !video.paused && !failed) { status.textContent = '正在缓冲…'; status.hidden = false; }
    });
    video.addEventListener('pause', () => { status.hidden = true; });
    video.addEventListener('error', fail);
    video.addEventListener('ended', () => {
      playButton.textContent = '重新播放';
      playButton.hidden = false;
      playButton.disabled = false;
    });
    if ('IntersectionObserver' in window) {
      const observer = new IntersectionObserver(entries => {
        if (entries.some(entry => entry.intersectionRatio < 0.1)) video.pause();
      }, {threshold: [0, 0.1]});
      observer.observe(video);
    }
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) workflowVideos.forEach(video => video.pause());
  });

  if (!$('#demo-app')) return;
  const initial = [
    {id:'account',name:'登录与账号',screens:3,art:'green',status:'done',requirementStatus:'done',version:'1.2',review:false,notes:'',change:'账号流程说明更新'},
    {id:'discover',name:'发现与搜索',screens:4,art:'lilac',status:'doing',requirementStatus:'doing',version:'1.2',review:true,notes:'',change:'新增搜索无结果的展示说明'},
    {id:'detail',name:'内容详情',screens:3,art:'sand',status:'done',requirementStatus:'doing',version:'1.2',review:true,notes:'',change:'底部操作区域和设计说明有调整'},
    {id:'saved',name:'收藏夹',screens:2,art:'blue',status:'todo',requirementStatus:'todo',version:'1.3',review:false,notes:'',change:'收藏操作的反馈说明有更新'},
    {id:'notifications',name:'通知中心',screens:3,art:'rose',status:'blocked',requirementStatus:'blocked',version:'1.3',review:false,notes:'等待确认消息类型与跳转目标',change:'通知列表新增了一种展示状态'},
    {id:'settings',name:'设置与偏好',screens:2,art:'green',status:'todo',requirementStatus:'todo',version:'unassigned',review:false,notes:'',change:'偏好设置的文案有更新'}
  ];
  function fresh() { return initial.map(item=>({...item})); }
  let items=fresh();
  try {
    const stored=JSON.parse(read(KEY)||'null');
    if(Array.isArray(stored)) items=initial.map(base=>{
      const entry=stored.find(row=>row && row.id===base.id); if(!entry) return {...base};
      return {...base,status:Object.hasOwn(labels,entry.status)?entry.status:base.status,requirementStatus:Object.hasOwn(labels,entry.requirementStatus)?entry.requirementStatus:base.requirementStatus,version:['1.2','1.3','unassigned'].includes(entry.version)?entry.version:base.version,review:typeof entry.review==='boolean'?entry.review:base.review,notes:typeof entry.notes==='string'?entry.notes.slice(0,600):base.notes};
    });
  } catch { items=fresh(); }
  let view='sections', currentId=null, dragId=null, guided=false;
  const guide = text => { $('#guided-status').textContent=text; };
  $('#begin-guided-demo').addEventListener('click',()=>{guided=true;const item=items.find(i=>i.id==='detail');item.status='done';item.review=false;view='sections';$('#demo-search').value='';$('#demo-status').value='all';persist();render();guide('第 1 步：内容详情已完成。现在点击「模拟设计更新」，观察完成状态是否保留。');$('#simulate-update').focus();});
  const content=$('#demo-content'), dialog=$('#section-dialog');
  function persist() { return write(KEY,JSON.stringify(items)); }
  function savedMessage(text) { announce(text+(storageAvailable?'':' 当前浏览器禁止持久保存，刷新后可能重置。')); }
  function phone(art,variant=0) {return `<div class="mini-phone" aria-hidden="true"><div class="phone-top"></div><div class="phone-cover ${escape(art)} ${variant===2?'round':''}"></div><div class="phone-line"></div><div class="phone-line short"></div><div class="phone-line"></div><div class="phone-action"></div></div>`;}
  function art(item,count=2) { return `<div class="card-art" data-art="${escape(item.art)}">${Array.from({length:count},(_,index)=>phone(item.art,index)).join('')}</div>`; }
  function status(item) {return `<span class="status ${item.status}">${labels[item.status]}</span>`;}
  function render() {
    $$('.demo-nav button').forEach(button=>{const selected=button.dataset.view===view;button.classList.toggle('selected',selected);button.setAttribute('aria-pressed',String(selected));});
    $('#change-count').textContent=String(items.filter(i=>i.review).length);
    $('#demo-filters').hidden=view!=='sections';
    $('#view-title').textContent={sections:'设计分区',versions:'需求与版本',changes:'近期变更'}[view];
    $('#view-description').textContent={sections:'按分区看设计，把细节留在该在的位置。',versions:'把相关设计与 PRD，安排到同一次交付。',changes:'开发进度保留，变化的影响由你确认。'}[view];
    if(view==='sections') {
      const query=$('#demo-search').value.trim().toLocaleLowerCase(), filter=$('#demo-status').value;
      const filtered=items.filter(i=>(filter==='all'||i.status===filter)&&i.name.toLocaleLowerCase().includes(query));
      content.innerHTML=filtered.length?`<div class="demo-cards">${filtered.map(i=>`<button class="module-card" data-open="${i.id}" aria-label="打开${i.name}，${labels[i.status]}${i.review?'，设计待复核':''}">${art(i)}<div class="card-info"><h4>${i.name}</h4><p class="card-meta">${i.screens} 个子页面 · 1 份 PRD</p><div class="card-bottom">${status(i)}${i.review?'<span class="review-label">↻ 待复核</span>':'<span class="review-label muted">→</span>'}</div></div></button>`).join('')}</div>`:'<div class="empty-state"><strong>没有匹配的分区</strong><p>试试其他名称，或清除筛选条件。</p><button class="button outline small" data-clear-filters>清除筛选</button></div>';
      $('#demo-summary').textContent=`${filtered.length} / ${items.length} 个分区 · 视觉顺序`;
    } else if(view==='versions') {
      const versions=[['1.2','v1.2 · 浏览体验'],['1.3','v1.3 · 体验完善'],['unassigned','未归入版本']];
      content.innerHTML=`<div class="version-board">${versions.map(([id,name])=>`<section class="version-column" data-version="${id}" aria-label="${name}"><h4>${name}</h4><p>${items.filter(i=>i.version===id).length} 条示例需求</p>${items.filter(i=>i.version===id).map(i=>`<div class="requirement-card" draggable="true" data-drag-id="${i.id}"><button class="text-button" data-open="${i.id}" aria-label="打开${i.name}的关联设计"><strong>${i.name}</strong></button><label class="sr-only" for="req-${i.id}">${i.name}需求状态</label><select class="requirement-status" id="req-${i.id}" data-requirement="${i.id}">${Object.entries(labels).map(([key,label])=>`<option value="${key}" ${i.requirementStatus===key?'selected':''}>${label}</option>`).join('')}</select><small>PRD + 关联设计 · 拖动调整版本</small></div>`).join('')}</section>`).join('')}</div><p class="demo-help">可以拖动需求卡片调整版本；也可打开关联设计，用版本菜单调整。需求与设计进度独立管理。</p>`;
      $('#demo-summary').textContent='2 个版本 · 6 条示例需求';
    } else {
      const changes=items.filter(i=>i.review);
      content.innerHTML=changes.length?`<div class="changes-list">${changes.map(i=>`<article class="change-item"><span class="change-icon" aria-hidden="true">↻</span><div><h4>${i.name}</h4><p>${i.change}</p><p>原开发进度：${labels[i.status]} · 待复核</p></div><button class="button outline small" data-open="${i.id}">查看变化 →</button></article>`).join('')}</div><p class="demo-help">此演示聚焦尚未复核的变化。实际 App 的近期变更还保留历史记录。</p>`:'<div class="empty-state"><strong>本次变化已复核</strong><p>可以点击“模拟设计更新”，再体验一次。</p></div>';
      $('#demo-summary').textContent=`${changes.length} 个分区待复核 · 合成变更`;
    }
  }
  function openSection(id) {
    const item=items.find(i=>i.id===id);if(!item) return;currentId=id;
    $('#dialog-title').textContent=item.name;
    $('#dialog-description').textContent=`${item.screens} 个子页面 · 已关联 PRD · 原创合成设计`;
    $('#dialog-previews').innerHTML=['主要页面','加载状态','空状态'].map((label,index)=>`<div>${art({...item,art:index===1?'blue':item.art},1)}<p>${label} / 示例</p></div>`).join('');
    $('#detail-status').value=item.status;$('#detail-version').value=item.version;$('#detail-notes').value=item.notes;
    $('#dialog-prd').textContent=`${item.name} PRD`;$('#demo-prd-text').hidden=true;$('#view-demo-prd').textContent='查看说明';
    $('#dialog-review').innerHTML=item.review?'<p><strong>设计有更新，开发进度暂时保留。</strong><br>请判断变化是否影响已有实现。</p><button class="button" data-review="modify">需要修改</button><button class="button" data-review="keep">不影响当前实现</button>':'';
    $('#dialog-feedback')?.remove();
    if(!dialog.open) dialog.showModal();
  }
  $$('.demo-nav button').forEach(button=>button.addEventListener('click',()=>{view=button.dataset.view;render();}));
  $('#demo-search').addEventListener('input',render);$('#demo-status').addEventListener('change',render);
  content.addEventListener('click',e=>{const button=e.target.closest('[data-open]');if(button) openSection(button.dataset.open);if(e.target.closest('[data-clear-filters]')){$('#demo-search').value='';$('#demo-status').value='all';render();$('#demo-search').focus();}});
  content.addEventListener('change',e=>{const id=e.target.dataset.requirement;if(!id||!Object.hasOwn(labels,e.target.value))return;const item=items.find(i=>i.id===id);if(item){item.requirementStatus=e.target.value;persist();savedMessage(`已更新“${item.name}”需求状态；设计进度仍为${labels[item.status]}。`);}});
  content.addEventListener('dragstart',e=>{const card=e.target.closest('[data-drag-id]');if(!card)return;dragId=card.dataset.dragId;e.dataTransfer.effectAllowed='move';e.dataTransfer.setData('text/plain',dragId);});
  content.addEventListener('dragover',e=>{const column=e.target.closest('[data-version]');if(column&&dragId){e.preventDefault();e.dataTransfer.dropEffect='move';column.classList.add('drag-over');}});
  content.addEventListener('dragleave',e=>{const column=e.target.closest('[data-version]');if(column&&!column.contains(e.relatedTarget))column.classList.remove('drag-over');});
  content.addEventListener('drop',e=>{const column=e.target.closest('[data-version]');if(!column||!dragId)return;e.preventDefault();const item=items.find(i=>i.id===dragId);if(item){item.version=column.dataset.version;persist();render();savedMessage('示例需求已调整版本归属。');}dragId=null;});
  content.addEventListener('dragend',()=>{dragId=null;$$('.drag-over').forEach(c=>c.classList.remove('drag-over'));});
  $('#simulate-update').addEventListener('click',()=>{const item=guided?items.find(i=>i.id==='detail'&&!i.review):items.find(i=>!i.review&&(i.status==='done'||i.status==='doing'))||items.find(i=>!i.review);if(!item){announce('所有分区都有待复核变化，请先打开分区确认影响。');return;}item.review=true;persist();view='changes';render();if(guided){guide(`第 2 步：内容详情仍为${labels[item.status]}，同时待复核。点击「查看变化」，阅读 PRD 并确认是否影响实现。`);content.querySelector('[data-open=detail]')?.focus();}savedMessage(`“${item.name}”模拟更新已到达，原${labels[item.status]}状态保持不变。`);});
  $('#save-demo-detail').addEventListener('click',()=>{const item=items.find(i=>i.id===currentId);if(!item)return;item.status=$('#detail-status').value;item.version=$('#detail-version').value;item.notes=$('#detail-notes').value.slice(0,600);persist();dialog.close();render();(content.querySelector('[data-open='+currentId+']')||$('#simulate-update')).focus();savedMessage('演示记录已保存。');});
  $('#dialog-review').addEventListener('click',e=>{const button=e.target.closest('[data-review]');if(!button)return;const item=items.find(i=>i.id===currentId);if(!item)return;item.review=false;if(button.dataset.review==='modify')item.status='doing';item.notes=$('#detail-notes').value.slice(0,600);item.version=$('#detail-version').value;persist();render();openSection(currentId);if(guided&&currentId==='detail')guide('第 3 步：已确认变化影响。点击详情中的「查看关联需求」，核对对应 PRD 和版本。');$('#show-linked-requirement').focus();savedMessage(button.dataset.review==='modify'?'已确认需要修改，进度改为进行中。':'已确认不影响当前实现，原进度保留。');});
  $('#show-linked-requirement').addEventListener('click',()=>{dialog.close();view='versions';render();if(guided&&currentId==='detail'){const reviewed=!items.find(i=>i.id==='detail').review;guide(reviewed?'演示完成：从已完成设计的更新提醒，走到复核与关联需求。可继续查看下方早期试点方案。':'已找到关联需求。设计尚待复核，请打开内容详情确认变化影响。');if(reviewed)guided=false;}content.querySelector('[data-open='+currentId+']')?.focus();});
  $('#view-demo-prd').addEventListener('click',()=>{$('#demo-prd-text').hidden=!$('#demo-prd-text').hidden;$('#view-demo-prd').textContent=$('#demo-prd-text').hidden?'查看说明':'收起说明';});
  $('#copy-demo-context').addEventListener('click',()=>{const item=items.find(i=>i.id===currentId);if(!item)return;copy(`【Layrune 官网合成演示，不是真实开发资料】\n分区：${item.name}\n开发进度：${labels[$('#detail-status').value]}\n关联 PRD：${item.name} PRD（示例）\n需求版本：${$('#detail-version').value==='unassigned'?'未归入版本':$('#detail-version').value}\n\n开发说明示例：先核对设计与 PRD，明确范围与缺失资料，再进行实现和验收。\n\n用户补充要求：\n${$('#detail-notes').value.trim()||'验收加载、空态、重试与返回路径；交付时列出测试结果。'}`);});
  $('#reset-demo').addEventListener('click',()=>{items=fresh();guided=false;guide('任务：让一个已完成分区收到更新，保留进度，确认影响后找到关联需求。');view='sections';$('#demo-search').value='';$('#demo-status').value='all';persist();render();savedMessage('已恢复合成演示的初始内容。');});
  render();
})();
