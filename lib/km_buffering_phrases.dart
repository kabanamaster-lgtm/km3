class KmBufferingPhraseGenerator {
  static const List<String> _subjects = [
    'O router', 'A torradeira', 'O hamster', 'A equipa técnica', 'O comando',
    'O pinguim', 'A avó', 'O satélite', 'O gato', 'A batata',
    'O DJ', 'A vizinha', 'O polvo', 'O padeiro', 'A televisão',
    'O estagiário', 'A batata-doce', 'O astronauta', 'A impressora', 'O realizador',
  ];

  static const List<String> _actions = [
    'está a negociar', 'foi buscar', 'anda a procurar', 'está a convencer',
    'está a preparar', 'foi consultar', 'anda a investigar', 'está a treinar',
    'está a esconder', 'foi acordar', 'anda a organizar', 'está a afinar',
    'está a medir', 'foi chamar', 'está a ensinar', 'anda a perseguir',
    'está a testar', 'foi pedir', 'está a explicar', 'anda a inventar',
  ];

  static const List<String> _endings = [
    'um cabo HDMI que só funciona às terças-feiras',
    'a última batata frita do pacote',
    'um carregador emprestado em 2009',
    'o manual de instruções em latim',
    'uma ligação à Internet por pombo-correio',
    'o botão secreto do comando',
    'um técnico que está em hora de almoço',
    'a senha do Wi-Fi do vizinho',
    'um micro-ondas com ambições artísticas',
    'a legenda que fugiu do ecrã',
    'um cachecol para o servidor',
    'a password escrita num guardanapo',
    'um disco rígido com saudades',
    'o último neurónio disponível',
    'uma antena feita de esparguete',
    'o elevador para a nuvem',
    'um adaptador que ninguém assume',
    'o mapa do tesouro da fibra ótica',
    'uma tomada com medo de eletricidade',
    'o técnico que percebe de tudo menos disto',
    'um café duplo para o processador',
    'a autorização da comissão dos pixels',
    'um contrato com os duendes da rede',
    'a chave da sala dos servidores',
    'um plano B escrito a lápis',
    'o carregamento lento de uma tartaruga',
    'uma reunião urgente com os pixeis',
    'um tradutor de sinais de fumo',
    'a última migalha de largura de banda',
    'um mapa para encontrar o sinal',
    'o botão de avançar no tempo',
    'um satélite que perdeu o GPS',
    'uma desculpa convincente para o router',
    'o livro de reclamações da Internet',
    'um camião cheio de megabytes',
    'a equipa de resgate dos fotogramas',
    'um bilhete só de ida para a fibra',
    'a senha da sala de controlo',
    'um guarda-redes para os pacotes de dados',
    'a pausa para café dos cabos',
    'um despertador para o modem',
    'o último comboio de bits',
    'um mapa para sair do buffering',
    'a licença para acelerar os dados',
    'um plano de fuga para os megabytes',
    'a comissão de boas-vindas aos fotogramas',
    'um GPS para encontrar o servidor',
    'o último pacote de dados da despensa',
    'um capacete para proteger os pixels',
    'a reunião anual dos cabos perdidos',
  ];

  static const int total = _subjects.length * _actions.length * _endings.length;

  static String phraseAt(int index) {
    final safe = index % total;
    final subject = _subjects[safe ~/ (_actions.length * _endings.length)];
    final action = _actions[(safe ~/ _endings.length) % _actions.length];
    final ending = _endings[safe % _endings.length];
    return '$subject $action $ending';
  }
}
