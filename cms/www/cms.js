// Event delegation — works after renderUI re-renders the page
$(document).on('click', '.cms-tab', function () {
  var tab = $(this).data('tab');
  $('.cms-tab').removeClass('active');
  $('.cms-panel').removeClass('active');
  $(this).addClass('active');
  $('#tab-' + tab).addClass('active');
  // Force DataTables to recalculate after a table panel becomes visible
  if (tab === 'items' || tab === 'categories') {
    setTimeout(function () { $(window).trigger('resize'); }, 100);
  }
});

// Clear a fileInput after a successful save (Shiny has no updateFileInput).
$(document).on('shiny:connected', function () {
  Shiny.addCustomMessageHandler('reset-file', function (id) {
    var $el = $('#' + id);
    $el.val('');
    $el.closest('.input-group').find('input[type=text]').val('');
    $('#' + id + '_progress').css('visibility', 'hidden');
    Shiny.setInputValue(id, null);
  });
});
