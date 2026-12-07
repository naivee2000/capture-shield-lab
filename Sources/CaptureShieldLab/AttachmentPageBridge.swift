import WebKit
import CaptureCore

@MainActor enum AttachmentPageBridge {
    enum Observation: String { case advance, pending, uploading, visible, failed, stale, sent, removed }
    private static let contextScript = #"""
    (() => {
      const editors=[...document.querySelectorAll('[data-composer-markdown][contenteditable="true"],#prompt-textarea[contenteditable="true"],textarea#prompt-textarea,textarea#mobile-composer-prompt')];
      const visible=e=>{const r=e.getBoundingClientRect(),s=getComputedStyle(e);return !e.closest('[hidden],[inert],[aria-hidden="true"]')&&r.width>0&&r.height>0&&s.display!=='none'&&s.visibility!=='hidden';};
      if(editors.filter(visible).length!==1||[...document.querySelectorAll('input[type="password"],input[type="email"]')].some(visible))return null;
      window.captureShieldAttachmentDocument??="__DOCUMENT_ID__";
      return location.href+'\n'+window.captureShieldAttachmentDocument;
    })()
    """#
    static func context(in webView: WKWebView, preview: Bool) async -> String? {
        guard AttachmentPolicy.allows(webView.url, preview: preview) else { return nil }
        return (try? await webView.evaluateJavaScript(contextScript.replacingOccurrences(of: "__DOCUMENT_ID__", with: UUID().uuidString), in: nil, contentWorld: ChatPageAdapter.world)) as? String
    }
    static func identity(in webView: WKWebView, preview: Bool) async -> String? {
        guard AttachmentPolicy.allows(webView.url, preview: preview) else { return nil }
        return (try? await webView.evaluateJavaScript("window.captureShieldAttachmentDocument ? location.href+'\\n'+window.captureShieldAttachmentDocument : null", in: nil, contentWorld: ChatPageAdapter.world)) as? String
    }
    /// Opt-in development diagnostic: control structure only, no values or page text.
    static func controlDiagnostics(in webView: WKWebView, preview: Bool) async -> String {
        guard AttachmentPolicy.allows(webView.url, preview: preview) else { return "Unsupported page" }
        return (try? await webView.evaluateJavaScript(#"""
        (()=>{
          const editors=[...document.querySelectorAll('[data-composer-markdown][contenteditable="true"],#prompt-textarea[contenteditable="true"],textarea#prompt-textarea,textarea#mobile-composer-prompt')];
          const editor=editors[0], scope=(editor?.closest('form')||editor?.closest('[data-composer-body]'));
          const ancestors=[];for(let e=editor?.parentElement;e&&ancestors.length<7;e=e.parentElement)ancestors.push({tag:e.tagName,id:e.id,role:e.getAttribute('role'),composerBody:e.hasAttribute('data-composer-body')});
          return JSON.stringify({editors:editors.length,scope:scope?.tagName||null,ancestors,
            inputs:[...document.querySelectorAll('input[type="file"]')].map(e=>({accept:e.accept,disabled:e.disabled,inScope:!!scope?.contains(e),form:!!e.form,sameForm:!!editor?.closest('form')&&e.form===editor.closest('form')})),
            trigger:[...document.querySelectorAll('button')].filter(e=>e.id==='composer-plus-btn'||/^(Add files|Add photos|添加文件|添加照片)/.test(e.getAttribute('aria-label')||'')).map(e=>({id:e.id,label:e.getAttribute('aria-label'),expanded:e.getAttribute('aria-expanded'),controls:e.getAttribute('aria-controls')}))});
        })()
        """#, in: nil, contentWorld: ChatPageAdapter.world)) as? String ?? "Control inspection unavailable"
    }
    // The bridge retains DOM references, never composer text or network credentials.
    // Generic inputs need composer/form association or a synchronous click from a
    // recognized attachment action. Merely appearing elsewhere is never association.
    static func request(in webView: WKWebView, preview: Bool, id: UUID, document: String) async -> Bool {
        guard AttachmentPolicy.allows(webView.url, preview: preview) else { return false }
        let script = #"""
        return (()=>{
          if(location.href+'\n'+window.captureShieldAttachmentDocument!==doc)return false;
          window.captureShieldAttachment?.cancel();
          if(window.captureShieldOutstandingPicker)return false;
          const editor=[...document.querySelectorAll('[data-composer-markdown][contenteditable="true"],#prompt-textarea[contenteditable="true"],textarea#prompt-textarea,textarea#mobile-composer-prompt')].find(e=>e.getBoundingClientRect().height>0);
          const scope=(editor?.closest('form')||editor?.closest('[data-composer-body]'))||(captureShieldAttachmentPreview?document.body:null);
          if(!scope)return false;
          const visible=e=>{const r=e.getBoundingClientRect(),s=getComputedStyle(e);return !e.closest('[hidden],[inert],[aria-hidden="true"]')&&r.width>0&&r.height>0&&s.display!=='none'&&s.visibility!=='hidden';};
          const files=()=>[...document.querySelectorAll('input[type="file"]')];
          const associated=new WeakSet(), images=new Map([...scope.querySelectorAll('img')].map(e=>[e,e.getAttribute('src')]));
          const initialAlerts=new Set(scope.querySelectorAll('[role="alert"]'));
          const initialPopups=new Set(scope.querySelectorAll('button[aria-haspopup],[role="button"][aria-haspopup]'));
          const backgroundThumbnails=new Map();
          const state={id,editor,scope,href:location.href,clicked:false,opened:false,menuClicked:false,delivered:false,filename:null};
          const events=new AbortController();
          let observer, cancelled=false, scheduled=false, last;
          const post=value=>window.webkit.messageHandlers.captureShieldImageEvent.postMessage({id,doc,value});
          const changed=()=>{
            if(cancelled||scheduled)return;
            scheduled=true;
            queueMicrotask(()=>{
              scheduled=false;
              if(cancelled)return;
              if(state.href===location.href&&state.sent&&state.card&&!state.card.isConnected){if(last!=='sent')post('sent');last='sent';return}
              if(state.href!==location.href||!editor.isConnected){if(last!=='stale')post('stale');last='stale';return}
              if(!state.clicked){post('advance');return}
              const value=state.observe();
              if(value!==last){last=value;post(value)}
            });
          };
          state.cancel=()=>{state.cancelled=true;cancelled=true;observer?.disconnect();events.abort();backgroundThumbnails.clear()};
          const acceptsImage=e=>!e.hasAttribute('capture')&&!e.webkitdirectory&&(!e.accept||/^(\*|\*\/\*)$/.test(e.accept.trim())||/image\/|\.png|\.jpe?g/i.test(e.accept));
          const inComposer=e=>scope instanceof HTMLFormElement?e.form===scope:scope.contains(e)&&!e.form;
          const guestMenu=()=>editor.id==='mobile-composer-prompt'&&scope.querySelector('#octane-mobile-composer-actions-popover[popover]');
          const imageInput=e=>!e.disabled&&acceptsImage(e)&&(associated.has(e)||(!guestMenu()&&inComposer(e)&&(state.opened||!!e.accept)));
          const label=e=>{const aria=e.getAttribute('aria-label');if(aria)return aria.trim();const copy=e.cloneNode(true);copy.querySelectorAll('kbd,[aria-hidden="true"]').forEach(n=>n.remove());return (copy.textContent||'').replace(/\s+/g,' ').trim();};
          const attachmentButton=e=>e&&scope.contains(e)&&(e.id==='composer-plus-btn'||/^(Add photos & files|Add photos and files|Add files and more|Add files|Attach files|Attach|添加照片和文件|添加照片与文件|添加文件等内容|添加文件等|添加文件|上传文件)$/.test(label(e)));
          const photoAction=e=>/^(添加照片|上传照片|Add photos|Upload photos)$/.test(label(e));
          const menuLabel=e=>/^(Add photos|Upload photos|添加照片|上传照片|Add photos & files|Add photos and files|Upload from computer|Upload files|添加照片和文件|添加照片与文件|从计算机上传|上传文件)(?:\s*(?:Upload from computer|从计算机上传))?$/.test(label(e));
          // The mobile/guest composer uses a native HTML popover next to
          // its trigger. Its generic file action can require login even when
          // the separate photo action is enabled.
          const photoPopover=()=>{
            const trigger=state.trigger;
            if(!trigger?.isConnected||!scope.contains(trigger))return null;
            const linked=trigger.popoverTargetElement;
            if(linked?.matches('#octane-mobile-composer-actions-popover[popover]'))return linked;
            const sibling=trigger.parentElement?.querySelector(':scope > #octane-mobile-composer-actions-popover[popover]');
            return sibling&&scope.contains(sibling)?sibling:null;
          };
          const menuRoot=()=>{const id=state.trigger?.getAttribute('aria-controls');return (id&&document.getElementById(id))||photoPopover();};
          const attachmentMenu=e=>e&&e!==state.trigger&&state.opened&&!e.disabled&&e.getAttribute('aria-disabled')!=='true'&&menuRoot()?.contains(e)&&
            (guestMenu()?photoAction(e):menuLabel(e));
          document.addEventListener('click',e=>{
            const button=e.target.closest?.('button');const isTrigger=!!button&&(button===state.trigger||(!state.trigger&&attachmentButton(button)));
            if(isTrigger)state.trigger=button;
            if((isTrigger&&!guestMenu())||attachmentMenu(e.target.closest?.('button,[role="menuitem"]'))){
              state.opened=true;state.inAttachmentAction=true;queueMicrotask(()=>state.inAttachmentAction=false);
            }
            if(e.target instanceof HTMLInputElement&&e.target.type==='file'){
              if(state.inAttachmentAction&&acceptsImage(e.target)&&(!guestMenu()||inComposer(e.target)))associated.add(e.target);
              if(imageInput(e.target)&&(!state.input||state.input===e.target)&&!state.delivered&&!window.captureShieldOutstandingPicker){
                state.input=e.target;state.clicked=true;window.captureShieldOutstandingPicker=id;
              }
            }
          },{capture:true,signal:events.signal});
          document.addEventListener('change',e=>{
            if(e.target===state.input&&state.delivered&&[...e.target.files].some(f=>f.name===state.filename)){
              state.fileChanged=true;changed();
            }
          },{capture:true,signal:events.signal});
          const sendButtons=()=>[...scope.querySelectorAll('button')].filter(e=>visible(e)&&
            (e.matches('[data-testid="send-button"],#composer-submit-button')||/^(Send|Send prompt|Send message|发送|发送消息)$/.test(e.getAttribute('aria-label')||'')||(captureShieldAttachmentPreview&&e.id==='send')));
          const enabled=b=>!b.disabled&&b.getAttribute('aria-disabled')!=='true';
          const removesFile=b=>{
            const name=b?.getAttribute('aria-label')||'';
            return /^(?:Remove (?:file|image|attachment)|(?:删除|移除)(?:文件|图片|附件))\s*[:：]\s*/i.test(name)&&
              name.replace(/^[^:：]+[:：]\s*/,'')===state.filename;
          };
          const siblingThumbnail=img=>{
            const button=img.closest('button,[role="button"]');
            if(!button||img.alt!==state.filename||button.getAttribute('aria-label')!==state.filename)return false;
            // The live guest composer puts Remove next to its thumbnail button.
            // A neighboring upload with a different filename is never evidence.
            const group=button.parentElement;
            if(!group||group===scope)return false;
            const remove=[...group.querySelectorAll('button[aria-label]')].find(b=>visible(b)&&removesFile(b));
            if(!remove)return false;
            state.card=button;state.removeButton=remove;return true;
          };
          const rememberCard=()=>{
            if(state.card?.isConnected)return;
            for(const el of scope.querySelectorAll('[aria-haspopup],[data-testid="file-thumbnail"],[data-testid="attachment-preview"],img')){
              if(el.getAttribute('aria-label')===state.filename||el.getAttribute('title')===state.filename||el.getAttribute('alt')===state.filename){
                if(el.tagName==='IMG'&&siblingThumbnail(el))return;
                state.card=el.tagName==='IMG'?el.parentElement:el;return;
              }
            }
          };
          document.addEventListener('click',e=>{
            if(!state.fileChanged||!(e.isTrusted||captureShieldAttachmentPreview))return;
            rememberCard();
            const b=e.target.closest?.('button,[role="button"]');
            if(b&&sendButtons().includes(b)&&enabled(b)){state.sent=true;changed()}
            if(b&&(b===state.removeButton||(state.card?.contains(b)&&/^(Remove (file|image|attachment)|删除(文件|图片|附件)|移除(文件|图片|附件))$/.test(b.getAttribute('aria-label')||'')))){
              state.removeRequested=true;changed();
            }
          },{capture:true,signal:events.signal});
          scope.addEventListener('submit',e=>{
            if(state.fileChanged&&e.isTrusted&&sendButtons().includes(e.submitter)){state.sent=true;changed()}
          },{capture:true,signal:events.signal});
          state.permitChooser=filename=>{
            const editors=[...document.querySelectorAll('[data-composer-markdown][contenteditable="true"],#prompt-textarea[contenteditable="true"],textarea#prompt-textarea,textarea#mobile-composer-prompt')].filter(visible);
            if(cancelled||state.delivered||editors.length!==1||editors[0]!==editor||
              [...document.querySelectorAll('input[type="email"],input[type="password"]')].some(visible)||
              !state.input?.isConnected||!imageInput(state.input))return false;
            state.delivered=true;state.filename=filename;changed();return true;
          };
          state.advance=()=>{
            if(!editor.isConnected||location.href!==state.href)return false;
            if(state.clicked)return true;
            if(!state.opened){
              const candidates=files().filter(e=>inComposer(e)&&!e.disabled&&acceptsImage(e));
              const known=window.captureShieldKnownImageInput?.deref();
              const guest=guestMenu();
              let direct;
              if(guest){
                // The live photo action can dispatch to the generic file input.
                // Learn its actual target only after an earlier thumbnail verified it.
                const photos=[...guest.querySelectorAll('button,[role="menuitem"]')].filter(e=>
                  !e.disabled&&e.getAttribute('aria-disabled')!=='true'&&photoAction(e));
                if(photos.length===1&&known&&candidates.includes(known))direct=known;
              }else if(known&&candidates.includes(known)){direct=known}
              else if(candidates.length===1&&candidates[0].accept.split(',').every(t=>/^(image\/(?:\*|png|jpe?g)|\.(?:png|jpe?g))$/i.test(t.trim()))){direct=candidates[0]}
              if(direct){associated.add(direct);direct.click();return state.clicked}
              const buttons=[...scope.querySelectorAll('button')].filter(e=>visible(e)&&!e.disabled&&attachmentButton(e));
              if(buttons.length>1)return false;
              if(buttons.length===1){state.opened=true;state.trigger=buttons[0];buttons[0].click();return true;}
            }
            if(!state.menuClicked){
              const items=[...(menuRoot()?.querySelectorAll('button,[role="menuitem"]')||[])].filter(e=>visible(e)&&!e.querySelector('button,[role="menuitem"]')&&attachmentMenu(e));
              if(items.length===1){state.menuClicked=true;items[0].click();return true;}
              // Some popup triggers use pointerdown instead of click. Try once, only
              // when this recognized trigger still explicitly reports closed.
              if(!state.pointerAttempted&&state.trigger?.getAttribute('aria-expanded')==='false'){
                state.pointerAttempted=true;
                for(const type of ['pointerdown','pointerup'])state.trigger.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerId:1,pointerType:'mouse',isPrimary:true,button:0,buttons:type==='pointerdown'?1:0}));
                return true;
              }
            }
            if(photoPopover())return false;
            const eligible=files().filter(imageInput);
            // The current site has multiple specialized image controls plus one
            // generic file input in the same chat form. Prefer that unique generic
            // control only after the recognized attachment trigger was activated.
            const generic=state.trigger&&state.opened&&scope instanceof HTMLFormElement
              ? eligible.filter(e=>e.form===scope&&(!e.accept||/^(\*|\*\/\*)$/.test(e.accept.trim()))) : [];
            const selected=generic.length===1?generic[0]:eligible.length===1?eligible[0]:null;
            if(selected){state.clicked=true;state.input=selected;selected.click();return true;}
            return false;
          };
          state.observe=()=>{
            if(!editor.isConnected||location.href!==state.href)return 'stale';
            if(!state.delivered||!state.fileChanged)return 'pending';
            if(state.sent&&state.card&&!state.card.isConnected)return 'sent';
            if(state.removeRequested&&!state.card?.isConnected)return 'removed';
            const alerts=[...scope.querySelectorAll('[role="alert"]')].filter(e=>!initialAlerts.has(e)&&visible(e));
            if(alerts.some(e=>/fail|error|unable|limit|失败|错误|无法|限制/i.test(e.textContent||'')))return 'failed';
            const associatedPreview=e=>{
              if(siblingThumbnail(e))return true;
              const known=e.closest('[data-testid="file-thumbnail"],[data-testid="attachment-preview"],[data-testid="composer-file"]');
              const card=known||e.parentElement;
              if(!card)return false;
              const named=e.getAttribute('alt')===state.filename||(known&&(known.textContent||'').includes(state.filename))||
                [...card.querySelectorAll('[title],[aria-label]')].some(n=>n.getAttribute('title')===state.filename||n.getAttribute('aria-label')===state.filename);
              const removable=[...card.querySelectorAll('button[aria-label]')].some(b=>visible(b)&&/^(Remove file|Remove image|Remove attachment|删除文件|移除文件|删除图片|移除图片|删除附件|移除附件)$/.test(b.getAttribute('aria-label')||''));
              if(named&&removable){state.card=card;return true}return false;
            };
            const added=[...scope.querySelectorAll('img')].filter(e=>(!images.has(e)||images.get(e)!==e.getAttribute('src'))&&visible(e)&&e.complete&&e.naturalWidth>0&&associatedPreview(e));
            // Current ChatGPT uses a filename-labelled popup thumbnail; Remove
            // lives inside its menu and is not permanently visible. Match only
            // the newly delivered filename, never arbitrary decorative images.
            const popupPreview=[...scope.querySelectorAll('button[aria-haspopup],[role="button"][aria-haspopup]')].some(card=>{
              if(initialPopups.has(card)||!visible(card)||card.getAttribute('aria-haspopup')==='false')return false;
              const named=card.getAttribute('aria-label')===state.filename||card.getAttribute('title')===state.filename||
                (card.getAttribute('aria-labelledby')||'').split(/\s+/).some(id=>document.getElementById(id)?.textContent?.trim()===state.filename);
              if(!named)return false;
              state.card=card;
              if([...card.querySelectorAll('img')].some(e=>visible(e)&&e.complete&&e.naturalWidth>0))return true;
              return [card,...card.querySelectorAll('*')].some(e=>{
                if(!visible(e))return false;
                const match=getComputedStyle(e).backgroundImage.match(/^url\(["']?(blob:[^"')]+|data:image\/[^"')]+)["']?\)$/);
                if(!match)return false;
                const url=match[1];
                if(!backgroundThumbnails.has(url)){const image=new Image();image.onload=changed;image.onerror=changed;image.src=url;backgroundThumbnails.set(url,image);}
                const image=backgroundThumbnails.get(url);return image.complete&&image.naturalWidth>0;
              });
            });
            if(!added.length&&!popupPreview)return 'pending';
            if([...scope.querySelectorAll('[role="progressbar"],[aria-busy="true"]')].some(visible))return 'uploading';
            const send=sendButtons();
            if(send.length>1||(!captureShieldAttachmentPreview&&send.length!==1)||(send.length===1&&!enabled(send[0])))return 'uploading';
            window.captureShieldKnownImageInput=new WeakRef(state.input);
            return 'visible';
          };
          state.focus=()=>{
            if(state.observe()!=='visible')return false;
            const active=document.activeElement;
            if(active===editor)return true;
            if(active&&active!==document.body&&active!==state.input&&active!==state.trigger&&!menuRoot()?.contains(active))return false;
            editor.focus({preventScroll:true});return document.activeElement===editor;
          };
          window.captureShieldAttachment=state;
          observer=new MutationObserver(records=>{
            const popup=!state.clicked&&menuRoot();
            if(!scope.isConnected||!editor.isConnected||records.some(r=>scope.contains(r.target)||
              (popup&&(popup.contains(r.target)||[...r.addedNodes].some(n=>n.contains(popup))))))changed();
          });
          observer.observe(document.documentElement,{childList:true,subtree:true,attributes:true,characterData:true});
          for(const name of ['load','transitionend','animationend']){
            document.addEventListener(name,e=>{if(scope.contains(e.target)||menuRoot()?.contains(e.target))changed()},{capture:true,signal:events.signal});
          }
          state.advance();changed();
          return true;
        })()
        """#
        return (try? await webView.callAsyncJavaScript(script, arguments: ["id":id.uuidString,"doc":document,
            "captureShieldAttachmentPreview":preview], in: nil, contentWorld: ChatPageAdapter.world)) as? Bool ?? false
    }

    static func claim(in webView: WKWebView, id: UUID?, document: String?, filename: String?) async -> Bool {
        // The delegate has no request ID. Keep an issued click's ticket until
        // its callback drains, even when its native request was cancelled.
        let script = #"""
        const ticket=window.captureShieldOutstandingPicker;
        const s=window.captureShieldAttachment;
        if(ticket!==id&&s?.id===ticket&&!s.cancelled)return false;
        delete window.captureShieldOutstandingPicker;
        return !!ticket&&ticket===id&&s?.id===id&&location.href+'\n'+window.captureShieldAttachmentDocument===doc&&s.permitChooser(filename);
        """#
        return (try? await webView.callAsyncJavaScript(script, arguments: ["id":id?.uuidString ?? "",
            "doc":document ?? "", "filename":filename ?? ""], in: nil, contentWorld: ChatPageAdapter.world)) as? Bool ?? false
    }

    static func advance(in webView: WKWebView, id: UUID) async {
        _ = try? await webView.evaluateJavaScript("if(window.captureShieldAttachment?.id==='\(id.uuidString)')window.captureShieldAttachment.advance()", in: nil, contentWorld: ChatPageAdapter.world)
    }
    static func focus(in webView: WKWebView, id: UUID) async {
        _ = try? await webView.evaluateJavaScript("if(window.captureShieldAttachment?.id==='\(id.uuidString)')window.captureShieldAttachment.focus()", in: nil, contentWorld: ChatPageAdapter.world)
    }
    static func cancel(in webView: WKWebView, id: UUID) async {
        _ = try? await webView.evaluateJavaScript("if(window.captureShieldAttachment?.id==='\(id.uuidString)'){window.captureShieldAttachment.cancel();delete window.captureShieldAttachment}", in: nil, contentWorld: ChatPageAdapter.world)
    }
}
