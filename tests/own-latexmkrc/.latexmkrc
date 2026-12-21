# Records each run in own-rule.log, for ci.yml to count
add_cus_dep('glo', 'gls', 0, 'own_glossary_rule');
sub own_glossary_rule {
    system("echo '$_[0]' >> own-rule.log");
    return system('makeglossaries', $_[0]);
}
