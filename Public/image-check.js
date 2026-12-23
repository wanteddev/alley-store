/*
 * 고른 이미지가 조건에 맞는지 **고르는 순간** 알려준다.
 *
 * 서버도 같은 검사를 한다. 그쪽이 진짜 방어선이고 여기는 없어도 된다. 그런데
 * 서버만 있으면 사람이 파일을 고르고 → 올리기를 누르고 → 왕복을 기다린 뒤에야
 * "정사각형이어야 합니다" 를 본다. 1024×768 을 골랐다는 사실은 고른 순간에 이미
 * 정해져 있었다.
 *
 * 스크립트가 없어도 올리는 데 지장이 없다. 그때는 서버가 같은 말을 조금 늦게
 * 할 뿐이다.
 *
 * 외부 라이브러리를 안 쓰는 것은 취향이 아니라 제약이다. CSP 가 `script-src 'self'`
 * 라 CDN 에서 아무것도 못 받는다.
 */
(function () {
    "use strict";

    /** PNG 파일 시그니처. 이 여덟 바이트로 시작하지 않으면 PNG 가 아니다. */
    var SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

    /*
     * 머리 24바이트에서 크기를 읽는다.
     *
     * PNG 는 시그니처 뒤 첫 청크가 반드시 `IHDR` 이고 그 안에 크기가 있다. 규격이
     * 그렇게 정해 두어서 앞부분만 읽으면 된다. 서버의 `PNGInspection` 과 같은 일을
     * 한다.
     */
    async function readSize(file) {
        var bytes = new Uint8Array(await file.slice(0, 24).arrayBuffer());
        if (bytes.length < 24) return null;

        for (var i = 0; i < SIGNATURE.length; i++) {
            if (bytes[i] !== SIGNATURE[i]) return null;
        }
        if (String.fromCharCode.apply(null, bytes.subarray(12, 16)) !== "IHDR") return null;

        var view = new DataView(bytes.buffer);
        return { width: view.getUint32(16, false), height: view.getUint32(20, false) };
    }

    /*
     * 규칙에 맞는지 본다. 맞으면 null, 아니면 사람에게 할 말.
     *
     * 문구는 서버와 같은 뜻이어야 한다. 같은 파일을 두고 여기서는 이렇게 말하고
     * 서버는 저렇게 말하면, 둘 중 어느 쪽이 진짜인지 묻게 된다.
     */
    function complain(size, rule, label) {
        if (!size) {
            return label + "은 PNG 여야 합니다. 확장자만 바꾼 파일일 수 있습니다.";
        }
        if (size.width !== size.height) {
            return (
                label + "은 정사각형이어야 합니다. 고른 파일: " +
                size.width + "×" + size.height + "."
            );
        }
        if (rule.exactly) {
            if (rule.exactly.indexOf(size.width) < 0) {
                var list = rule.exactly.slice().sort(function (a, b) { return b - a; })
                    .map(function (edge) { return edge + "×" + edge; }).join(" 또는 ");
                return (
                    label + "은 " + list + " 여야 합니다. 고른 파일: " +
                    size.width + "×" + size.width + "."
                );
            }
        } else if (size.width < rule.atLeast) {
            return (
                label + "은 " + rule.atLeast + "×" + rule.atLeast + " 이상이어야 합니다. " +
                "고른 파일: " + size.width + "×" + size.width + "."
            );
        }
        return null;
    }

    /** `data-image-rule` 을 읽는다. `atLeast:32` 또는 `exactly:512,1024`. */
    function parseRule(raw) {
        var parts = (raw || "").split(":");
        if (parts[0] === "exactly") {
            return {
                exactly: parts[1].split(",").map(function (value) {
                    return parseInt(value, 10);
                })
            };
        }
        return { atLeast: parseInt(parts[1], 10) || 0 };
    }

    /*
     * 하나의 파일 입력을 지켜본다.
     *
     * 오류는 그 입력 바로 아래에 둔다. 화면 위쪽의 알림 줄에 띄우면 칸이 여럿일 때
     * 어느 칸 이야기인지 알 수 없다.
     */
    function watch(input) {
        var rule = parseRule(input.dataset.imageRule);
        var label = input.dataset.imageLabel || "이미지";
        var form = input.form;
        var button = form && form.querySelector("button[type=submit]");

        // 그림 자체가 버튼인 자리(`.icon-well`)다. 고른 순간 바로 올린다.
        //
        // 누르기 → 고르기 → **다시 올리기 누르기** 는 한 걸음이 남는다. 그 걸음을
        // 잊으면 고른 것이 반영되지 않은 채로 화면을 떠나고, 무엇이 잘못됐는지
        // 알려주는 것도 없다. 고른 것이 곧 뜻이라 되물을 것이 없다.
        var autoSubmits = input.dataset.autoSubmit === "1";
        var well = input.closest(".icon-well");
        if (autoSubmits && button) button.hidden = true;

        var note = document.createElement("p");
        note.className = "field-error";
        note.hidden = true;
        // 그림 자리에서는 입력이 그림 위에 겹쳐 있어서 그 바로 뒤에 두면 그림 안에
        // 글자가 들어간다. 그림 옆 설명 칸 끝에 붙인다. 폼 안에 두면 긴 문장이
        // 그림 칸 폭의 폼을 넓혀서 그림이 한쪽으로 쏠리고 제목과 설명이 밀린다.
        var side = well && (input.closest(".icon-field") || input.closest(".identity"));
        var body = side && side.querySelector(".icon-field-body, .identity-body");
        if (well && body) body.appendChild(note);
        else if (autoSubmits && form) form.appendChild(note);
        else input.insertAdjacentElement("afterend", note);

        // 올리는 동안의 표시. 그림 위에는 돌아가는 고리를, 그림 아래에는 글로 적는다.
        //
        // 예전에는 그림을 흐리게만 했는데, 원래 연한 아이콘과 구별되지 않아서 고른 뒤
        // 아무 일도 안 일어난 것처럼 보였다. 글을 그림 안에 넣지 않는 것은 메뉴 막대
        // 아이콘 칸(56px)에는 고리와 글이 함께 들어갈 자리가 없어서다.
        var status = null;
        if (well && form) {
            var spinner = document.createElement("span");
            spinner.className = "icon-well-spinner";
            spinner.setAttribute("aria-hidden", "true");
            well.appendChild(spinner);

            // 처음부터 빈 채로 두고 글만 바꾼다. 감춰 둔 것을 드러내면서 글을 넣으면
            // 일부 화면 낭독기가 읽지 않는다.
            status = document.createElement("p");
            status.className = "field-note icon-well-status";
            status.setAttribute("role", "status");
            form.appendChild(status);
        }

        // 미리보기를 걷을 때 되돌릴 원래 모습. 뒤로 가기로 돌아왔을 때 쓴다.
        var original = well && (well.querySelector("img") || well.querySelector(".icon-well-empty"));

        // 한 번 보내면 페이지를 떠날 때까지 다시 보내지 않는다. 고리가 덮여 있어도
        // 키보드(Space)로는 파일 고르기를 다시 열 수 있다.
        var submitting = false;

        function setBusy(on) {
            if (!well) return;
            well.classList.toggle("icon-well-busy", on);
            well.setAttribute("aria-busy", on ? "true" : "false");
            if (status) status.textContent = on ? "올리는 중…" : "";
        }

        // 올리는 동안 칸 위에 파일을 놓으면 칸이 받지 않아(pointer-events) 브라우저가
        // 그 파일을 열며 페이지를 떠난다. 그러면 올리던 것도 끊긴다.
        function swallowDrop(event) {
            if (submitting || (well && well.classList.contains("icon-well-busy"))) event.preventDefault();
        }
        document.addEventListener("dragover", swallowDrop);
        document.addEventListener("drop", swallowDrop);

        // 뒤로 가기로 돌아오면 브라우저가 떠날 때의 화면을 그대로 꺼내 준다(bfcache).
        // 그대로 두면 끝난 업로드가 영영 돌아가는 것처럼 보이고, 같은 파일을 다시
        // 골라도 값이 같아 change 가 오지 않는다.
        // 미리보기를 걷고 원래 그림으로 되돌린다. 올라가지 않은 그림이 저장된 것처럼 남지 않게.
        function restoreOriginal() {
            var current = well && well.querySelector("img");
            if (original && current && current !== original) current.replaceWith(original);
        }

        window.addEventListener("pageshow", function (event) {
            if (!event.persisted) return;
            submitting = false;
            setBusy(false);
            input.value = "";
            restoreOriginal();
        });

        // 고를 때마다 번호를 매긴다. 검사나 미리보기를 기다리는 사이 다른 파일을 고르면 새
        // 처리가 시작되고, 앞선 처리는 깨어난 뒤 자기가 마지막이 아니면 그대로 물러난다.
        // 그래야 늦게 끝난 앞의 처리가 새로 고른 것과 함께 폼을 한 번 더 보내지 않는다.
        var latest = 0;

        input.addEventListener("change", async function () {
            if (submitting) return;
            var mine = ++latest;
            var file = input.files[0];
            if (!file) {
                // 고르기를 취소하면 빈 선택으로 change 가 오는 브라우저가 있다. 검사 중이던 앞의
                // 처리는 번호가 밀려 물러나므로 여기서 표시를 걷지 않으면 "올리는 중" 이 남는다.
                note.hidden = true;
                if (button) button.disabled = false;
                setBusy(false);
                restoreOriginal();
                return;
            }

            // 고른 순간 바로 보인다. 크기 검사는 파일을 읽어야 해서 짧게라도 기다리는데,
            // 그 사이 아무 표시가 없으면 고른 것이 먹혔는지 알 수 없다.
            if (autoSubmits) setBusy(true);

            var message;
            try {
                message = complain(await readSize(file), rule, label);
            } catch (error) {
                // 파일을 못 읽는 경우다. 여기서 막지 않고 서버에 맡긴다.
                message = null;
            }
            if (mine !== latest) return;

            note.textContent = message || "";
            note.hidden = !message;
            // 누를 수 있는데 반드시 실패하는 버튼을 남기지 않는다.
            if (button) button.disabled = !!message;

            if (message) {
                setBusy(false);
                restoreOriginal();
                // 같은 파일을 고쳐서 다시 고르면 값이 같아 change 가 안 온다.
                input.value = "";
                return;
            }
            if (autoSubmits && form) {
                await showPreview(file, mine);
                if (mine !== latest) return;
                submitting = true;
                form.submit();
            }
        });

        // 고른 그림을 칸에 미리 보여 줘서 무엇이 올라가는지 알 수 있게 한다.
        //
        // `blob:` 주소가 아니라 `data:` 로 읽는다. CSP 의 `img-src` 가 `data:` 만
        // 허용해서 `blob:` 은 깨진 그림이 된다. 아이콘은 작아서 읽는 비용도 없다.
        // 그림이 그려진 뒤에 보낸다. 먼저 보내면 페이지를 떠나느라 안 그려질 수 있다.
        // 못 읽거나 오래 걸려도 올리기는 막지 않는다.
        function showPreview(file, mine) {
            if (!well) return Promise.resolve();
            return new Promise(function (resolve) {
                var done = false;
                function finish() {
                    if (done) return;
                    done = true;
                    resolve();
                }
                setTimeout(finish, 800);

                var reader = new FileReader();
                reader.onerror = finish;
                reader.onload = function () {
                    // 그 사이 다른 파일을 골랐으면 늦게 읽힌 이 그림으로 새것을 덮지 않는다.
                    if (mine !== latest) return finish();
                    var preview = well.querySelector("img");
                    if (!preview) {
                        preview = document.createElement("img");
                        preview.alt = "";
                        if (original) original.replaceWith(preview);
                        else well.prepend(preview);
                    } else if (preview === original) {
                        // 원래 그림은 뒤로 가기 때 되돌리려고 남겨 둔다.
                        preview = original.cloneNode(false);
                        original.replaceWith(preview);
                    }
                    preview.onload = finish;
                    preview.onerror = finish;
                    preview.src = reader.result;
                };
                reader.readAsDataURL(file);
            });
        }
    }

    document.querySelectorAll("input[type=file][data-image-rule]").forEach(watch);
})();
