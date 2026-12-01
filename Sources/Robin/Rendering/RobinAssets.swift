/// Browser support shared by live pages and static exports.
public enum RobinAssets {
    public static let runtimePath = "/assets/robin-runtime-v4.js"
    public static let runtimeScript = #"""
    (()=>{
      const apply=(key,value)=>{
        document.querySelectorAll('[data-robin-state][data-robin-active-class]').forEach(node=>{
          if(node.dataset.robinState===key)node.classList.toggle(node.dataset.robinActiveClass,value);
        });
        document.querySelectorAll('[data-robin-hide-when]').forEach(node=>{
          if(node.dataset.robinHideWhen===key)node.hidden=value;
        });
      };
      document.querySelectorAll('[data-robin-toggle]').forEach(input=>{
        const key=input.dataset.robinToggle;
        let value=input.checked;
        const storageKey=input.dataset.robinPersist;
        if(input.hasAttribute('data-robin-color-scheme')){
          let stored=null;
          try{stored=storageKey?localStorage.getItem(storageKey):null}catch{}
          value=stored===null?matchMedia('(prefers-color-scheme: dark)').matches:stored==='true';
          input.checked=value;
          document.documentElement.dataset.theme=value?'dark':'light';
        }else if(storageKey){
          try{const stored=localStorage.getItem(storageKey);if(stored!==null)value=stored==='true'}catch{}
          input.checked=value;
        }
        apply(key,value);
        input.addEventListener('change',()=>{
          value=input.checked;
          if(storageKey){try{localStorage.setItem(storageKey,String(value))}catch{}}
          if(input.hasAttribute('data-robin-color-scheme'))document.documentElement.dataset.theme=value?'dark':'light';
          apply(key,value);
        });
      });
      document.querySelectorAll('[data-robin-dialog-open]').forEach(button=>{
        const dialog=document.getElementById(button.dataset.robinDialogOpen);
        if(!(dialog instanceof HTMLDialogElement)||typeof dialog.showModal!=='function')return;
        button.hidden=false;
        button.addEventListener('click',()=>dialog.showModal());
      });
      document.querySelectorAll('[data-robin-dialog-dismiss]').forEach(dialog=>{
        dialog.addEventListener('click',event=>{
          if(event.target!==dialog)return;
          const rect=dialog.getBoundingClientRect();
          if(event.clientX<rect.left||event.clientX>rect.right||event.clientY<rect.top||event.clientY>rect.bottom)dialog.close();
        });
      });
      document.querySelectorAll('[data-robin-popover]').forEach(popover=>{
        const trigger=[...document.querySelectorAll('[data-robin-popover-trigger]')].find(button=>button.dataset.robinPopoverTrigger===popover.id);
        if(!trigger)return;
        const place=()=>{
          const anchor=trigger.getBoundingClientRect();
          popover.style.removeProperty('position-anchor');
          popover.style.removeProperty('position-area');
          popover.style.removeProperty('justify-self');
          popover.style.removeProperty('align-self');
          const width=popover.getBoundingClientRect().width||parseFloat(getComputedStyle(popover).width)||320;
          const left=Math.max(16,Math.min(anchor.left,innerWidth-width-16));
          let top=anchor.bottom+8;
          const height=popover.scrollHeight||160;
          if(top+height>innerHeight-16)top=Math.max(16,anchor.top-height-8);
          popover.style.position='fixed';
          popover.style.inset='auto';
          popover.style.left=`${left}px`;
          popover.style.top=`${top}px`;
        };
        popover.addEventListener('beforetoggle',event=>{
          if(event.newState==='open'){place();requestAnimationFrame(place)}
        });
        addEventListener('resize',()=>{if(popover.matches(':popover-open'))place()});
      });
    })();
    """#
}
