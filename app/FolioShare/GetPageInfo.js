// Safari 分享时在网页里跑一下：把页面标题、网址、选中的字交给分享扩展（Safari 不一定把标题放进分享内容里，真机上实测就有没给的时候）
var GetPageInfo = function() {};

GetPageInfo.prototype = {
    run: function(args) {
        var selection = "";
        try { selection = window.getSelection().toString(); } catch (e) {}
        var og = document.querySelector('meta[property="og:title"]');
        args.completionFunction({
            "title": document.title || "",
            "ogTitle": og ? (og.getAttribute("content") || "") : "",
            "url": document.URL || "",
            "selection": selection
        });
    },
    finalize: function(args) {}
};

var ExtensionPreprocessingJS = new GetPageInfo;
