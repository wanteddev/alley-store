// 스크린샷 올리기 상자.
//
// 폼은 스크립트 없이도 간다. 여기서 하는 일은 둘뿐이다. 파일을 상자 위로 끌어오는 동안
// 놓아도 되는 자리라는 것을 보이고, 고르거나 놓자마자 "올리기" 를 누르지 않아도 올린다.
//
// 놓는 것 자체는 브라우저가 한다. 상자를 덮은 파일 칸 위에 놓으면 그 칸에 들어간다.
(function () {
    "use strict";

    document.querySelectorAll("form[data-screenshot-upload]").forEach(function (form) {
        var zone = form.querySelector(".dropzone");
        var input = form.querySelector('input[type="file"]');
        if (!zone || !input) return;

        // 고르거나 놓자마자 올리므로 "올리기" 는 스크립트가 없을 때만 쓴다. 남겨두면 아무것도
        // 고르지 않은 채 누르게 되고, 브라우저가 "파일을 선택하세요" 풍선만 띄운다.
        var actions = form.querySelector(".form-actions");
        if (actions) actions.hidden = true;

        ["dragenter", "dragover"].forEach(function (type) {
            zone.addEventListener(type, function () {
                zone.classList.add("dropzone-armed");
            });
        });
        ["dragleave", "drop"].forEach(function (type) {
            zone.addEventListener(type, function () {
                zone.classList.remove("dropzone-armed");
            });
        });

        var title = zone.querySelector(".dropzone-title");
        var titleText = title ? title.textContent : "";

        // 뒤로 가기로 돌아오면 브라우저가 떠날 때의 화면을 그대로 꺼내 준다(bfcache).
        // 그대로 두면 끝난 업로드가 계속 도는 것처럼 보이고 상자도 눌리지 않는다.
        window.addEventListener("pageshow", function (event) {
            if (!event.persisted) return;
            zone.classList.remove("dropzone-locked");
            if (title) title.textContent = titleText;
        });

        input.addEventListener("change", function () {
            if (!input.files || input.files.length === 0) return;
            // 올리는 동안 다시 놓으면 어느 것이 올라가는지 알 수 없게 된다.
            zone.classList.add("dropzone-locked");
            // 동영상 상자는 한 개만 받아서 장 수를 세지 않는다 (`data-uploading`).
            if (title) title.textContent = form.dataset.uploading || input.files.length + "장을 올리는 중입니다…";
            form.submit();
        });
    });
})();
